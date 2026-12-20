defmodule HologramPagesBenchmark.ManyComponentsPage do
  use Hologram.Page

  alias HologramPagesBenchmark.Components.Badge
  alias HologramPagesBenchmark.Components.Card
  alias HologramPagesBenchmark.Components.Counter

  route "/many-components"

  layout HologramPagesBenchmark.Components.Layout

  # Many small stateless components taking props and a slot, and stateful ones with actions of
  # their own. Highlighting changes a prop of every card, bumping one card's count changes one
  # card, and a counter's increment changes only that counter's state.
  @card_count 400
  @counter_count 40

  state :bumps, :integer, default: 0
  state :cards, :list
  state :counters, :list
  state :highlighted?, :boolean, default: false

  def init(_params, component, _server) do
    cards = Enum.map(1..@card_count//1, &%{count: rem(&1 * 31, 97), id: &1, title: "Card #{&1}"})

    put_state(component, cards: cards, counters: Enum.to_list(1..@counter_count//1))
  end

  def template do
    ~HOLO"""
    <p>
      <button id="toggle-highlight" $click="toggle_highlight">Highlight every card</button>
      <button id="bump-card" $click="bump_card">Bump a card</button>
    </p>
    <div>
      {%for counter <- @counters}
        <Counter cid="counter-{counter}" start={counter} />
      {/for}
    </div>
    <div>
      {%for card <- @cards}
        <Card count={card.count} highlighted?={@highlighted?} title={card.title} $key={card.id}>
          <Badge label="#{card.id}" tone={if rem(card.id, 2) == 0 do :even else :odd end} />
        </Card>
      {/for}
    </div>
    """
  end

  def action(:toggle_highlight, _params, component) do
    put_state(component, :highlighted?, not component.state.highlighted?)
  end

  # A different card each time, spread over the list by a prime step.
  def action(:bump_card, _params, component) do
    bumps = component.state.bumps
    index = rem(bumps * 37, length(component.state.cards))
    cards = List.update_at(component.state.cards, index, &%{&1 | count: &1.count + 1})

    put_state(component, bumps: bumps + 1, cards: cards)
  end
end
