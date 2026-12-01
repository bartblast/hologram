# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryChains.Module4 do
  use Hologram.Component
  use Hologram.DB

  alias Hologram.DB
  alias Hologram.Query.Stage
  alias Hologram.Test.Fixtures.Compiler.QueryChains.Module3, as: EagerEntity
  alias Hologram.Test.Fixtures.Entity.Module1, as: DeadEntity
  alias Hologram.Test.Fixtures.Entity.Module62, as: LazyEntity

  derived :lazy_rows, [LazyEntity], fn -> filter(LazyEntity, name == "a") end

  derived :lazy_names, :list, fn ->
    LazyEntity
    |> sort(name)
    |> DB.read()
    |> Enum.map(& &1.name)
  end

  @impl Component
  def template do
    ~HOLO""
  end

  def piped(name) do
    LazyEntity
    |> filter(name == ^name)
    |> take(5)
    |> DB.read()
  end

  def bare, do: DB.read(LazyEntity)

  def by_id(id) do
    DB.read(
      LazyEntity,
      id
    )
  end

  def branch(sorted?) do
    # credo:disable-for-next-line Credo.Check.Readability.NestedFunctionCalls
    DB.read(if sorted?, do: sort(LazyEntity, name), else: LazyEntity)
  end

  def staged_branch(named?) do
    # credo:disable-for-lines:3 Credo.Check.Refactor.PipeChainStart
    if(named?, do: LazyEntity, else: EagerEntity)
    |> sort(id)
    |> DB.read()
  end

  def counted do
    LazyEntity
    |> count()
    |> DB.read()
  end

  def in_fun(ids), do: Enum.map(ids, fn id -> DB.read(LazyEntity, id) end)

  def cut(predicates) do
    LazyEntity
    |> Stage.filter(predicates)
    |> DB.read()
  end

  def included do
    EagerEntity
    |> include(lazy)
    |> DB.read()
  end

  def through_path do
    EagerEntity
    |> filter(lazy.name == "a")
    |> DB.read()
  end

  def pinned_attribute(name) do
    EagerEntity
    |> Stage.filter([{name, "a"}])
    |> DB.read()
  end

  def included_then_counted(predicates) do
    EagerEntity
    |> include(lazy)
    |> Stage.filter(predicates)
    |> count()
    |> DB.read()
  end

  def included_then_sorted(key) do
    EagerEntity
    |> include(lazy)
    |> Stage.sort(key)
    |> DB.read()
  end

  def eager do
    EagerEntity
    |> filter(label == "a")
    |> DB.read()
  end

  def eager_bare, do: DB.read(EagerEntity)

  def eager_by_id(id), do: DB.read(EagerEntity, id)

  def dead_bare, do: DB.read(DeadEntity)

  def through_variable do
    query = filter(LazyEntity, name == "a")

    DB.read(query)
  end
end
