# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module5 do
  # Queries module attributes hold.

  use Hologram.Component
  use Hologram.DB

  alias Hologram.DB
  alias Hologram.Query
  alias Hologram.Test.Fixtures.Entity.Module15, as: Entity15
  alias Hologram.Test.Fixtures.Entity.Module2, as: Entity2

  # The attributes below build their queries while this module compiles.
  Code.ensure_compiled!(Entity15)
  Code.ensure_compiled!(Entity2)

  @no_entity %Query{entity: nil}

  @recent Entity2
          |> filter(a == true)
          |> take(5)

  @secrets sort(Entity15, token)

  @trusted trust(Entity15)

  derived :attribute_secrets, [Entity15], fn -> @secrets end

  derived :sorted_attribute_again, [Entity15], fn -> sort(@secrets, label) end

  @impl Component
  def template do
    ~HOLO""
  end

  def returned, do: @recent

  def read, do: DB.read(@recent)

  def handed_on, do: Enum.to_list(@recent)

  def staged(limit) do
    @recent
    |> sort(c)
    |> take(^limit)
  end

  def staged_branch(all?) do
    sort(if(all?, do: Entity2, else: @recent), c)
  end

  def in_head(@recent), do: true

  def in_case(query) do
    case query do
      @recent -> true
      _query -> false
    end
  end

  def in_match(query) do
    @recent = query
    true
  end

  def in_with(query) do
    # credo:disable-for-next-line Credo.Check.Readability.WithSingleClause
    with @recent <- query do
      true
    else
      _query -> false
    end
  end

  def in_fun_head do
    fn
      @recent -> true
      _query -> false
    end
  end

  def handwritten, do: %Query{entity: Entity15, trust: true}

  def no_entity, do: @no_entity

  def unknown_attribute do
    @recent
    |> skip(1)
    |> sort(nonexistent)
  end

  def read_secrets, do: DB.read(@secrets)

  def returned_secrets, do: @secrets

  def returned_trusted, do: @trusted
end
