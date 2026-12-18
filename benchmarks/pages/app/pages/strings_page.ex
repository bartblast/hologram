defmodule HologramPagesBenchmark.StringsPage do
  use Hologram.Page

  route "/strings"

  layout HologramPagesBenchmark.Components.Layout

  # A CSV-like text the actions take apart and put back together: String.split/2,
  # String.replace/3, padding, case changes and interpolation over every line, so the action is
  # string and binary work and the render a list of the lines it made.
  @line_count 80

  # The words the censor action steps through, each in one city, so each is found in as many lines.
  @censored ["North", "River", "Stone", "Town"]

  @cities ["North Hill", "River Gate", "Stone Bridge", "Old Town", "Gate Park"]
  @names ["anna", "bob", "carla", "dmitri", "eve", "frank", "greta"]

  state :censor_index, :integer, default: 0
  state :lines, :list, default: []
  state :style, :integer, default: 0
  state :text, :string
  state :word_count, :integer, default: 0

  def init(_params, component, _server) do
    text = build_text()

    component
    |> put_state(:text, text)
    |> reformat(text)
  end

  def template do
    ~HOLO"""
    <p>
      <button id="reformat" $click="reformat">Reformat</button>
      <button id="censor" $click="censor">Censor a word</button>
      {@word_count} words
    </p>
    <ol>
      {%for line <- @lines}
        <li>{line}</li>
      {/for}
    </ol>
    """
  end

  # Each click formats the lines in the next of three styles.
  def action(:reformat, _params, component) do
    component
    |> put_state(:style, rem(component.state.style + 1, 3))
    |> reformat(component.state.text)
  end

  # Each click hides the next word in the text and formats the result. The text in state stays as
  # it was, so every click finds the word and does the same work.
  def action(:censor, _params, component) do
    index = component.state.censor_index
    word = Enum.at(@censored, rem(index, length(@censored)))
    text = String.replace(component.state.text, word, String.duplicate("*", String.length(word)))

    component
    |> put_state(:censor_index, index + 1)
    |> reformat(text)
  end

  # The same text on every load, so every load does the same work.
  defp build_text do
    Enum.map_join(1..@line_count//1, "\n", fn id ->
      name = Enum.at(@names, rem(id * 3, length(@names)))
      city = Enum.at(@cities, rem(id * 11, length(@cities)))
      amount = rem(id * 1_047_299, 10_000_000)

      "#{id}; #{name} ;#{city};#{amount}"
    end)
  end

  defp reformat(component, text) do
    style = component.state.style

    lines =
      for line <- String.split(text, "\n") do
        [id, name, city, amount] =
          line
          |> String.split(";")
          |> Enum.map(&String.trim/1)

        format_line(style, id, name, city, String.to_integer(amount))
      end

    word_count =
      lines
      |> Enum.map(&length(String.split(&1)))
      |> Enum.sum()

    put_state(component, lines: lines, word_count: word_count)
  end

  defp format_line(0, id, name, city, amount) do
    number = String.pad_leading(id, 4, "0")

    "#{number} #{String.capitalize(name)} from #{city}: #{format_amount(amount)}"
  end

  defp format_line(1, id, name, city, amount) do
    "#{String.upcase(name)} (#{String.replace(city, " ", "-")}) ##{id} #{format_amount(amount)}"
  end

  defp format_line(2, id, name, city, amount) do
    initials =
      city
      |> String.split(" ")
      |> Enum.map_join(&String.first/1)

    number = String.pad_trailing(id, 5, ".")

    "#{name}@#{String.downcase(initials)} #{number} #{format_amount(amount)}"
  end

  # Cents as a decimal with a thousands separator, like 1,234.56.
  defp format_amount(cents) do
    whole =
      cents
      |> div(100)
      |> Integer.to_string()
      |> String.reverse()
      |> String.split("", trim: true)
      |> Enum.chunk_every(3)
      |> Enum.map_join(",", &Enum.join/1)
      |> String.reverse()

    fraction =
      cents
      |> rem(100)
      |> Integer.to_string()
      |> String.pad_leading(2, "0")

    "#{whole}.#{fraction}"
  end
end
