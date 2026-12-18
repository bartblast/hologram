defmodule HologramPagesBenchmark.BigListPage do
  use Hologram.Page

  alias HologramPagesBenchmark.Rows

  route "/big-list"

  layout HologramPagesBenchmark.Components.Layout

  # A big page where an action changes one row: how much of the render cost follows the page's
  # size rather than the change's.
  @row_count 1_000

  # The single-row changes a burst chains, each one an action and a render of its own.
  @burst_size 100

  state :burst_left, :integer, default: 0
  state :changes, :integer, default: 0
  state :rows, :list

  def init(_params, component, _server) do
    put_state(component, :rows, Rows.build(@row_count))
  end

  def template do
    ~HOLO"""
    <p>
      <button id="change-row" $click="change_row">Change a row</button>
      <button id="start-burst" $click="start_burst">Change rows one by one</button>
      {@changes} changes
    </p>
    <table>
      <tbody>
        {%for row <- @rows}
          <tr>
            <td>{row.id}</td>
            <td>{row.label}</td>
            <td>{row.value}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end

  def action(:change_row, _params, component) do
    change_row(component)
  end

  def action(:start_burst, _params, component) do
    component
    |> put_state(:burst_left, @burst_size)
    |> put_action(:burst_row)
  end

  def action(:burst_row, _params, component) do
    burst_left = component.state.burst_left - 1
    component = put_state(change_row(component), :burst_left, burst_left)

    if burst_left > 0 do
      put_action(component, :burst_row)
    else
      component
    end
  end

  # A different row each time, spread over the list by a prime step.
  defp change_row(component) do
    changes = component.state.changes

    put_state(component,
      changes: changes + 1,
      rows: Rows.change(component.state.rows, changes * 37)
    )
  end
end
