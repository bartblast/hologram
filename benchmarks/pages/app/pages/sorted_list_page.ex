defmodule HologramPagesBenchmark.SortedListPage do
  use Hologram.Page

  alias HologramPagesBenchmark.Rows

  route "/sorted-list"

  layout HologramPagesBenchmark.Components.Layout

  # The big list's rows, re-sorted and filtered by each action, so most of the page changes and
  # the action runs Enum pipelines over every row.
  @row_count 1_000

  # The lowest values the filter steps through.
  @min_values [0, 250, 500, 100]

  state :descending?, :boolean, default: false
  state :min_index, :integer, default: 0
  state :rows, :list
  state :sort, :atom, default: :id
  state :summary, :list
  state :visible, :list

  def init(_params, component, _server) do
    component
    |> put_state(:rows, Rows.build(@row_count))
    |> refresh()
  end

  def template do
    ~HOLO"""
    <p>
      <button id="sort-id" $click={:sort_by, field: :id}>Sort by id</button>
      <button id="sort-label" $click={:sort_by, field: :label}>Sort by label</button>
      <button id="sort-value" $click={:sort_by, field: :value}>Sort by value</button>
      <button id="next-filter" $click="next_filter">Next filter</button>
      {length(@visible)} rows
    </p>
    <p>
      {%for {bucket, count} <- @summary}
        <span>{bucket}: {count}</span>
      {/for}
    </p>
    <table>
      <tbody>
        {%for row <- @visible}
          <tr>
            <td>{row.rank}</td>
            <td>{row.id}</td>
            <td>{row.label}</td>
            <td>{row.value}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end

  # Sorting by the field already sorted by turns the order around.
  def action(:sort_by, %{field: field}, component) do
    descending? = field == component.state.sort and not component.state.descending?

    component
    |> put_state(descending?: descending?, sort: field)
    |> refresh()
  end

  def action(:next_filter, _params, component) do
    min_index = rem(component.state.min_index + 1, length(@min_values))

    component
    |> put_state(:min_index, min_index)
    |> refresh()
  end

  defp refresh(component) do
    %{descending?: descending?, min_index: min_index, rows: rows, sort: sort} = component.state
    min_value = Enum.at(@min_values, min_index)
    order = if descending?, do: :desc, else: :asc

    # A comprehension rather than Enum.filter/2, whose body recursion overflows the browser's stack
    # at 1,000 rows (#869).
    filtered = for row <- rows, row.value >= min_value, do: row

    visible =
      filtered
      |> Enum.sort_by(&Map.fetch!(&1, sort), order)
      |> Enum.with_index(1)
      |> Enum.map(fn {row, rank} -> Map.put(row, :rank, rank) end)

    summary =
      visible
      |> Enum.frequencies_by(&div(&1.value, 100))
      |> Enum.sort()

    put_state(component, summary: summary, visible: visible)
  end
end
