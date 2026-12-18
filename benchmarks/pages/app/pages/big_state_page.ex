defmodule HologramPagesBenchmark.BigStatePage do
  use Hologram.Page

  route "/big-state"

  layout HologramPagesBenchmark.Components.Layout

  # Groups of items in nested maps, each group with keyword list settings. Restocking updates
  # every item of every group through put_in/update_in and Map functions, retuning merges new
  # settings into every group's keyword list, and both render a summary row per group. Selling
  # changes one item deep in the state, though most of its time goes into summing every group up
  # again.
  @group_count 20
  @item_count 20

  state :groups, :map
  state :restocks, :integer, default: 0
  state :retunes, :integer, default: 0
  state :sales, :integer, default: 0
  state :summary, :list

  def init(_params, component, _server) do
    groups = Map.new(1..@group_count//1, &{&1, build_group(&1)})

    component
    |> put_state(:groups, groups)
    |> summarize()
  end

  def template do
    ~HOLO"""
    <p>
      <button id="restock" $click="restock">Restock every item</button>
      <button id="retune" $click="retune">Retune every group</button>
      <button id="sell" $click="sell">Sell an item</button>
    </p>
    <table>
      <tbody>
        {%for row <- @summary}
          <tr>
            <td>{row.id}</td>
            <td>{row.name}</td>
            <td>{row.quantity}</td>
            <td>{row.value}</td>
            <td>{row.low}</td>
            <td>{row.settings}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end

  def action(:restock, _params, component) do
    restocks = component.state.restocks + 1

    groups =
      Map.new(component.state.groups, fn {id, group} ->
        step = Keyword.get(group.settings, :restock_step)

        items =
          Map.new(group.items, fn {item_id, item} ->
            item =
              item
              |> update_in([:stock, :quantity], &(&1 + step))
              |> put_in([:stock, :restocked], restocks)
              |> Map.update!(:history, &Enum.take([step | &1], 5))

            {item_id, item}
          end)

        {id, %{group | items: items}}
      end)

    component
    |> put_state(groups: groups, restocks: restocks)
    |> summarize()
  end

  def action(:retune, _params, component) do
    retunes = component.state.retunes + 1

    groups =
      Map.new(component.state.groups, fn {id, group} ->
        settings =
          group.settings
          |> Keyword.merge(low_mark: rem(id + retunes, 10) + 1, restock_step: rem(retunes, 3) + 1)
          |> Keyword.update(:label, "", &String.upcase/1)
          |> Keyword.put(:retuned_at, retunes)

        {id, put_in(group, [:settings], settings)}
      end)

    component
    |> put_state(groups: groups, retunes: retunes)
    |> summarize()
  end

  # A different item each time, spread over the groups by prime steps.
  def action(:sell, _params, component) do
    sales = component.state.sales
    group_id = rem(sales * 37, @group_count) + 1
    item_id = rem(sales * 13, @item_count) + 1

    groups =
      update_in(component.state.groups, [group_id, :items, item_id, :stock, :quantity], fn
        0 -> 0
        quantity -> quantity - 1
      end)

    component
    |> put_state(groups: groups, sales: sales + 1)
    |> summarize()
  end

  # The same groups on every load, so every load does the same work.
  defp build_group(id) do
    items =
      Map.new(1..@item_count//1, fn item_id ->
        item = %{
          history: [],
          price: rem(id * item_id * 31, 997) + 1,
          stock: %{quantity: rem(id * item_id * 7, 23), restocked: 0}
        }

        {item_id, item}
      end)

    %{
      id: id,
      items: items,
      name: "Group #{id}",
      settings: [label: "group-#{id}", low_mark: rem(id, 10) + 1, restock_step: 1]
    }
  end

  defp summarize(component) do
    summary =
      component.state.groups
      |> Map.values()
      |> Enum.sort_by(& &1.id)
      |> Enum.map(&summarize_group/1)

    put_state(component, :summary, summary)
  end

  defp summarize_group(group) do
    low_mark = Keyword.fetch!(group.settings, :low_mark)
    items = Map.values(group.items)

    %{
      id: group.id,
      low: Enum.count(items, &(&1.stock.quantity < low_mark)),
      name: group.name,
      quantity: Enum.reduce(items, 0, &(&1.stock.quantity + &2)),
      settings: Enum.map_join(group.settings, ", ", fn {key, value} -> "#{key}: #{value}" end),
      value: Enum.reduce(items, 0, &(&1.stock.quantity * &1.price + &2))
    }
  end
end
