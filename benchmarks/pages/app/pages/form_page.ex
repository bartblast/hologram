defmodule HologramPagesBenchmark.FormPage do
  use Hologram.Page

  route "/form"

  layout HologramPagesBenchmark.Components.Layout

  # A sign-up form whose inputs are synchronized with state, so every keystroke is an action that
  # validates the whole form again: with chains that stop at the first failed check, try/rescue
  # around the parsing functions that raise, and the username compared with every taken one for
  # names too close to it.
  @taken_count 300

  @fields [:username, :email, :age, :birthday, :website]

  # A fixed date, so the age check gives the same result on every day.
  @today ~D[2026-12-01]

  state :errors, :map, default: %{}
  state :fields, :list
  state :taken, :list
  state :values, :map

  def init(_params, component, _server) do
    taken = Enum.map(1..@taken_count//1, &taken_name/1)
    values = Map.new(@fields, &{&1, ""})

    component
    |> put_state(fields: @fields, taken: taken, values: values)
    |> validate()
  end

  def template do
    ~HOLO"""
    <form>
      {%for field <- @fields}
        <p>
          <label for="{field}">{field}</label>
          <input
            id="{field}"
            type="text"
            value={@values[field]}
            $change={action: :validate, params: %{field: field}}
          />
          <span class="marked">{@errors[field]}</span>
        </p>
      {/for}
    </form>
    """
  end

  def action(:validate, params, component) do
    values = Map.put(component.state.values, params.field, params.event.value)

    component
    |> put_state(:values, values)
    |> validate()
  end

  # The same names on every load, so every load does the same work.
  defp taken_name(id) do
    syllables = ["an", "bo", "ca", "di", "el", "fo", "gu", "ha", "ir", "jo", "ka", "lu"]

    first = Enum.at(syllables, rem(id, 12))
    second = Enum.at(syllables, rem(id * 5, 12))
    third = Enum.at(syllables, rem(id * 7, 12))

    "#{first}#{second}#{third}#{rem(id, 10)}"
  end

  defp validate(component) do
    %{taken: taken, values: values} = component.state

    errors =
      for field <- @fields,
          {:error, message} <- [check(field, values[field], taken)],
          into: %{},
          do: {field, message}

    put_state(component, :errors, errors)
  end

  defp check(:username, value, taken) do
    with :ok <- check_length(value, 3, 20),
         :ok <- check_characters(value),
         :ok <- check_taken(value, taken) do
      check_similar(value, taken)
    end
  end

  defp check(:email, value, _taken) do
    with [local, domain] <- String.split(value, "@"),
         true <- local != "" and String.contains?(domain, "."),
         :ok <- check_length(domain, 4, 60) do
      :ok
    else
      {:error, _message} = error -> error
      _other -> {:error, "is not an email address"}
    end
  end

  defp check(:age, value, _taken) do
    with {:ok, age} <- parse_integer(value) do
      check_range(age, 13, 120)
    end
  end

  defp check(:birthday, value, _taken) do
    with {:ok, date} <- parse_date(value),
         :lt <- Date.compare(date, @today) do
      :ok
    else
      {:error, _message} = error -> error
      _later -> {:error, "is not in the past"}
    end
  end

  defp check(:website, value, _taken) do
    with {:ok, rest} <- strip_scheme(value),
         [host | _path] <- String.split(rest, "/"),
         [_name, _top_level | _rest] <- String.split(host, ".") do
      :ok
    else
      {:error, _message} = error -> error
      _other -> {:error, "has no domain"}
    end
  end

  defp check_characters(value) do
    allowed? =
      value
      |> String.to_charlist()
      |> Enum.all?(&(&1 in ?a..?z or &1 in ?0..?9))

    if allowed? do
      :ok
    else
      {:error, "takes only lowercase letters and digits"}
    end
  end

  defp check_length(value, min, max) do
    length = String.length(value)

    cond do
      length < min -> {:error, "needs at least #{min} characters"}
      length > max -> {:error, "takes at most #{max} characters"}
      true -> :ok
    end
  end

  defp check_range(number, min, max) when number in min..max//1, do: :ok
  defp check_range(_number, min, max), do: {:error, "must be between #{min} and #{max}"}

  defp check_similar(value, taken) do
    case Enum.find(taken, &(String.jaro_distance(value, &1) > 0.9)) do
      nil -> :ok
      name -> {:error, "is too close to #{name}"}
    end
  end

  defp check_taken(value, taken) do
    if value in taken, do: {:error, "is taken"}, else: :ok
  end

  defp parse_date(value) do
    {:ok, Date.from_iso8601!(value)}
  rescue
    ArgumentError -> {:error, "is not a date like 1990-05-17"}
  end

  defp parse_integer(value) do
    {:ok, String.to_integer(value)}
  rescue
    ArgumentError -> {:error, "is not a whole number"}
  end

  defp strip_scheme("https://" <> rest), do: {:ok, rest}
  defp strip_scheme("http://" <> rest), do: {:ok, rest}
  defp strip_scheme(_value), do: {:error, "must start with http:// or https://"}
end
