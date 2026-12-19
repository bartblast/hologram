defmodule HologramPagesBenchmark.BundlesPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramPagesBenchmark.Entities.Bundle
  alias HologramPagesBenchmark.Entities.Product

  route "/bundles"

  layout HologramPagesBenchmark.Components.Layout

  # A form that creates a bundle of products, edits it, copies it to a hundred samples and deletes
  # them all, all in the browser. Deleting one takes a fraction of a millisecond, too little for the
  # browser's clock, so the delete action deletes the samples along with the bundle. Every
  # keystroke validates the form against the bundle's declared rules, the first picked product is
  # the bundle's lead (a to-one) and the rest its products (a to-many). The page lists the bundles
  # with their lead and products included, which runs again after each write.
  @list_size 50

  # The products the form offers to pick from.
  @candidate_count 12

  # The samples one action creates.
  @sample_count 100

  # The category the candidates come from.
  @category :music

  state :discount, :string, default: ""
  state :editing_id, :id, default: nil
  state :errors, :map, default: %{}
  state :name, :string, default: ""
  state :picks, :list, default: []
  state :sample_ids, :list, default: []
  state :saved_links, :list, default: []

  derived :bundle_count, :integer, fn -> count(Bundle) end

  derived :bundles, [Bundle], fn ->
    Bundle
    |> include([lead, products])
    |> sort(name)
    |> take(^@list_size)
  end

  derived :candidates, [Product], fn ->
    Product
    |> filter(category == ^@category)
    |> sort(price)
    |> take(^@candidate_count)
  end

  def template do
    ~HOLO"""
    <form>
      <p>
        <label for="name">name</label>
        <input id="name" type="text" value={@name} $change={action: :validate, params: %{field: :name}} />
        <span class="marked">{@errors[:name]}</span>
      </p>
      <p>
        <label for="discount">discount</label>
        <input
          id="discount"
          type="text"
          value={@discount}
          $change={action: :validate, params: %{field: :discount}}
        />
        <span class="marked">{@errors[:discount]}</span>
      </p>
      <p>
        {%for {product, index} <- Enum.with_index(@candidates)}
          <button
            id="pick-{index}"
            type="button"
            class={if product.id in @picks do "highlighted" else nil end}
            $click={:pick, id: product.id}
          >{product.name}</button>
        {/for}
        <span class="marked">{@errors[:lead_id]}</span>
      </p>
      <p>
        <button id="save" type="button" $click="save">Save</button>
        <button id="create-samples" type="button" $click="create_samples">Create samples of it</button>
        <button id="delete" type="button" $click="delete">Delete</button>
        {@bundle_count} bundles
      </p>
    </form>
    <table>
      <tbody>
        {%for bundle <- @bundles}
          <tr class={if bundle.id == @editing_id do "highlighted" else nil end}>
            <td>{bundle.name}</td>
            <td>{bundle.discount}%</td>
            <td>{bundle.lead.name}</td>
            <td>{Enum.map_join(bundle.products, ", ", & &1.name)}</td>
          </tr>
        {/for}
      </tbody>
    </table>
    """
  end

  # In one action, and so in one batch. The last sample has the longest name, so when that one fits,
  # they all do.
  def action(:create_samples, _params, component) do
    fields = fields(component.state)

    errors =
      fields
      |> sample_fields(@sample_count)
      |> errors()
      |> Map.merge(errors(fields))

    if errors == %{} do
      create_samples(component, fields)
    else
      put_state(component, :errors, errors)
    end
  end

  # Deletes the bundle in the form and the samples made of it.
  def action(:delete, _params, component) do
    [component.state.editing_id | component.state.sample_ids]
    |> Enum.reject(&is_nil/1)
    |> Enum.each(fn id -> :ok = DB.delete(Bundle, id) end)

    put_state(component,
      discount: "",
      editing_id: nil,
      errors: %{},
      name: "",
      picks: [],
      sample_ids: [],
      saved_links: []
    )
  end

  def action(:pick, %{id: id}, component) do
    picks = component.state.picks

    # In the order they were picked, since the first one leads.
    toggled = if id in picks, do: List.delete(picks, id), else: List.insert_at(picks, -1, id)

    component
    |> put_state(:picks, toggled)
    |> validate()
  end

  def action(:save, _params, component) do
    component = validate(component)

    if component.state.errors == %{} do
      save(component)
    else
      component
    end
  end

  def action(:validate, %{event: %{value: value}, field: field}, component) do
    component
    |> put_state(field, value)
    |> validate()
  end

  # Creates a bundle and returns its id. A new entity records no links, so they're added by an
  # update after the create, in the same action and so the same batch.
  defp create(fields, links) do
    {:ok, created} =
      fields
      |> Bundle.new()
      |> DB.create()

    # An update with nothing recorded raises, so a bundle of one product skips it.
    if links != [] do
      {:ok, _bundle} =
        links
        |> Enum.reduce(created, &add_relationship(&2, :products, &1))
        |> DB.update()
    end

    created.id
  end

  # Added to the samples made before, so the delete action finds them all.
  defp create_samples(component, fields) do
    links = tl(component.state.picks)

    sample_ids =
      Enum.map(1..@sample_count//1, fn index ->
        fields
        |> sample_fields(index)
        |> create(links)
      end)

    put_state(component, :sample_ids, component.state.sample_ids ++ sample_ids)
  end

  defp save(%{state: %{editing_id: nil}} = component) do
    links = tl(component.state.picks)
    id = create(fields(component.state), links)

    put_state(component, editing_id: id, saved_links: links)
  end

  defp save(component) do
    %{editing_id: editing_id, picks: picks, saved_links: saved_links} = component.state
    links = tl(picks)

    bundle =
      Bundle
      |> filter(id == ^editing_id)
      |> one()
      |> DB.read()
      |> put_attribute(fields(component.state))

    added = Enum.reduce(links -- saved_links, bundle, &add_relationship(&2, :products, &1))
    edited = Enum.reduce(saved_links -- links, added, &delete_relationship(&2, :products, &1))

    {:ok, _bundle} = DB.update(edited)

    put_state(component, :saved_links, links)
  end

  defp describe(:required), do: "is required"
  defp describe({:format, _regex}), do: "takes only letters, digits and spaces"
  defp describe({:in, range}), do: "must be between #{range.first} and #{range.last}"
  defp describe({:max_length, max}), do: "takes at most #{max} characters"
  defp describe({:min_length, min}), do: "needs at least #{min} characters"
  defp describe({:type, :integer}), do: "is not a whole number"
  defp describe(_reason), do: "is not valid"

  # What's wrong with the given fields, as a text per field.
  defp errors(fields) do
    case Entity.validate(Bundle, fields) do
      :ok ->
        %{}

      {:error, violations} ->
        Map.new(violations, fn {field, reasons} ->
          {field, Enum.map_join(reasons, ", ", &describe/1)}
        end)
    end
  end

  # What the form would write, with a discount that isn't a whole number left as text, which the
  # validation then refuses for its type.
  defp fields(state) do
    discount =
      case Integer.parse(state.discount) do
        {number, ""} -> number
        _other -> state.discount
      end

    [discount: discount, lead_id: List.first(state.picks), name: state.name]
  end

  defp sample_fields(fields, index), do: Keyword.update!(fields, :name, &"#{&1} #{index}")

  defp validate(component) do
    errors =
      component.state
      |> fields()
      |> errors()

    put_state(component, :errors, errors)
  end
end
