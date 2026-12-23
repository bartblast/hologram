defmodule Hologram.Component.ReadyCheck do
  @moduledoc false

  # Warns about a ready?/1 in a template asking about a derived field that is always ready, which is
  # likely a mistake. A field is ready or not through the lazy entity types (sync_mode: :lazy) its
  # query reads, and through the fields and props it reads. The types are compiled by the time the
  # module is verified, which is when this is told. The data model may not be, so nothing here reads
  # it: it could be missing, or the previous build's.
  #
  # Only the field's declared type is known then, so nothing is told of a field that could not be
  # ready: one whose type leads to a lazy type through relationships or derived fields, which its
  # query could read, one whose type leads to the app's user entity type without telling which type
  # that is, one declared :integer, which could count rows of a lazy type, and one reading a prop.
  #
  # The warning names the module's file, without a line, because template code holds no lines of it.

  alias Hologram.Reflection

  @attribute :__hologram_ready_checks__

  @doc """
  Records the given field asked about in the template compiled in the given env, for the module to be
  checked when it is verified.
  """
  @spec record(any, Macro.Env.t()) :: :ok
  def record(field, %Macro.Env{module: module} = env) when is_atom(field) and module != nil do
    if not Module.has_attribute?(module, @attribute) do
      Module.register_attribute(module, @attribute, accumulate: true, persist: true)
      Module.put_attribute(module, :after_verify, {__MODULE__, :verify})
    end

    # The file as the env spells it, since Mix tells a warning again on a later compile only when its
    # file is absolute.
    Module.put_attribute(module, @attribute, {field, env.file})

    :ok
  end

  def record(_field, _env), do: :ok

  @doc """
  Warns about each field recorded for the given module that is always ready.
  """
  @spec verify(module) :: :ok
  def verify(module) do
    # A template can be written in a module with no fields of its own, like a helper one.
    if Reflection.component?(module) or Reflection.page?(module) do
      warn_always_ready(module)
    end

    :ok
  end

  # The names of the derived fields that are always ready. The fields come in the order they can be
  # computed, so each is told from the ones it reads in a single pass, however many share them.
  defp always_ready_fields(entries, props) do
    maybe_unready =
      Enum.reduce(entries, MapSet.new(props), fn entry, acc ->
        if may_read_lazy?(entry.type) or Enum.any?(entry.args, &(&1 in acc)),
          do: MapSet.put(acc, entry.name),
          else: acc
      end)

    for entry <- entries, entry.name not in maybe_unready, do: entry.name
  end

  # The relationships as declared where a type keeps them apart, since resolving their user entity
  # target reads the data model.
  defp declared_relationships(entity_type) do
    if Reflection.has_function?(entity_type, :__declared_relationships__, 0),
      do: entity_type.__declared_relationships__(),
      else: entity_type.__relationships__()
  end

  # The types a row of the given type leads to, directly, with :user_entity standing for the app's
  # user entity type where a relationship is declared with it.
  defp led_to_types(entity_type) do
    entity_type
    |> declared_relationships()
    |> Enum.concat(entity_type.__inverse_relationships__())
    |> Enum.concat(entity_type.__derived__())
    |> Enum.flat_map(fn {_name, type, _opts} -> List.wrap(type) end)
    |> Enum.filter(&(&1 == :user_entity or Reflection.entity?(&1)))
  end

  # A :user_entity met on the way is told of at the end, since the user entity type can come after it.
  # A walk that met that type has covered what it leads to. Otherwise it is unknown and could be lazy
  # or lead to a lazy type.
  defp may_lead_to_lazy?([], seen) do
    :user_entity in seen and not Enum.any?(seen, &Reflection.user_entity?/1)
  end

  defp may_lead_to_lazy?([:user_entity | rest], seen) do
    may_lead_to_lazy?(rest, [:user_entity | seen])
  end

  defp may_lead_to_lazy?([entity_type | rest], seen) do
    cond do
      Reflection.lazy_entity?(entity_type) -> true
      entity_type in seen -> may_lead_to_lazy?(rest, seen)
      true -> may_lead_to_lazy?(led_to_types(entity_type) ++ rest, [entity_type | seen])
    end
  end

  defp may_read_lazy?(:integer), do: true

  defp may_read_lazy?([type]), do: may_read_lazy?(type)

  defp may_read_lazy?(type), do: Reflection.entity?(type) and may_lead_to_lazy?([type], [])

  # A page has params instead, which it reads from its URL.
  defp prop_names(module) do
    if Reflection.component?(module) do
      Enum.map(module.__props__(), fn {name, _type, _opts} -> name end)
    else
      []
    end
  end

  defp warn_always_ready(module) do
    # A name that is no derived field, like a prop's, is left alone.
    always_ready = always_ready_fields(module.__derived__(), prop_names(module))

    :attributes
    |> module.__info__()
    |> Keyword.get_values(@attribute)
    |> Enum.concat()
    |> Enum.uniq()
    |> Enum.filter(fn {field, _file} -> field in always_ready end)
    |> Enum.each(fn {field, file} ->
      IO.warn(
        "ready?(#{inspect(field)}) is always true, because derived field #{inspect(field)} in #{inspect(module)} reads no lazy entity type (sync_mode: :lazy)",
        file: file,
        module: module
      )
    end)
  end
end
