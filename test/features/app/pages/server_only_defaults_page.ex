defmodule HologramFeatureTests.ServerOnlyDefaultsPage do
  use Hologram.Page
  use Hologram.DB

  alias HologramFeatureTests.Entities.Voucher

  # Evaluated when the page compiles, so the page's own code holds a copy of each list.
  @copied_attributes Voucher.__attributes__()
  @copied_policies Voucher.__policies__()

  route "/server-only-defaults"

  layout HologramFeatureTests.Components.DefaultLayout

  state :result, :string

  def init(_params, component, _server) do
    put_state(component, :result, nil)
  end

  # No label may be a substring of another - Wallaby matches a button by substring.
  def template do
    ~HOLO"""
    <p>
      <button $click="build_with_literal"> Build with a literal </button>
      <button $click="build_with_new"> Build with new </button>
      <button $click="build_in_erlang_named_module"> Build in an Erlang-named module </button>
      <button $click="build_with_same_date"> Build with the same date </button>
      <button $click="create_voucher"> Create a voucher </button>
      <button $click="read_attribute_list"> Read the attribute list </button>
      <button $click="read_copied_list"> Read a copied list </button>
      <button $click="read_copied_rules"> Read copied rules </button>
      <button $click="read_policy_rules"> Read the policy rules </button>
    </p>
    <p>
      Result: <strong id="result"><code>{@result}</code></strong>
    </p>
    """
  end

  # Every action runs in the BROWSER, where a struct never holds the default the type declares for
  # its server-only fields.
  def action(:build_with_literal, _params, component) do
    put_state(component, :result, "literal_#{kinds(%Voucher{name: "alpha"})}")
  end

  def action(:build_in_erlang_named_module, _params, component) do
    voucher = :hologram_feature_tests_voucher_builder.build("alpha")

    put_state(component, :result, "erlang_named_#{kinds(voucher)}")
  end

  def action(:build_with_new, _params, component) do
    voucher = Entity.new(Voucher, name: "alpha")

    put_state(component, :result, "new_#{kinds(voucher)}")
  end

  # The date is the default the type declares, written again in the page's own code.
  def action(:build_with_same_date, _params, component) do
    voucher = %Voucher{expires_on: ~D[2031-02-03], name: "alpha"}

    put_state(component, :result, "date_#{kind(voucher.expires_on)}")
  end

  def action(:create_voucher, _params, component) do
    voucher =
      Voucher
      |> Entity.new(name: "alpha")
      |> DB.create!()

    put_state(component, :result, "created_#{kinds(voucher)}")
  end

  def action(:read_attribute_list, _params, component) do
    put_state(component, :result, "list_#{code_default_kind(Voucher.__attributes__())}")
  end

  def action(:read_copied_list, _params, component) do
    put_state(component, :result, "copy_#{code_default_kind(@copied_attributes)}")
  end

  def action(:read_copied_rules, _params, component) do
    put_state(component, :result, "copied_rules_#{code_rule_kind(@copied_policies)}")
  end

  def action(:read_policy_rules, _params, component) do
    put_state(component, :result, "rules_#{code_rule_kind(Voucher.__policies__())}")
  end

  defp code_default_kind(attributes) do
    {:code, _type, opts} = List.keyfind(attributes, :code, 0)

    kind(opts[:default])
  end

  # The value the only rule with a condition compares the code with.
  defp code_rule_kind(policies) do
    [value] =
      for {:read, _to, _via, [code: {:==, value}], _name, _fields} <- policies, do: value

    kind(value)
  end

  defp kind(value) do
    if server_only?(value), do: "server_only", else: value
  end

  defp kinds(voucher) do
    "#{kind(voucher.code)}_#{kind(voucher.name)}"
  end
end
