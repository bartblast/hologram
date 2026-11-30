defmodule HologramFeatureTests.Components.ServerOnlyHtml.Component2 do
  use Hologram.Component

  alias HologramFeatureTests.Entities.Voucher

  # The struct holds the default the type declares for its code, a server-only attribute.
  prop :voucher, Voucher, default: %Voucher{}

  state :init_code, :string

  # It reads no state, so it's computed before init/3 too.
  derived :derived_code, :string, fn voucher -> shown_code(voucher) end

  def init(props, component, _server) do
    put_state(component, :init_code, shown_code(props.voucher))
  end

  def template do
    ~HOLO"""
    <p>
      Default code in the template: <strong id="default_template_code"><code>{shown_code(@voucher)}</code></strong>
    </p>
    <p>
      Default code in a derived field: <strong id="default_derived_code"><code>{@derived_code}</code></strong>
    </p>
    <p>
      Default code in init/3: <strong id="default_init_code"><code>{@init_code}</code></strong>
    </p>
    """
  end

  # Returns the code itself when the struct holds it, so a leak shows up as the code's text.
  defp shown_code(voucher) do
    if server_only?(voucher.code), do: "server_only", else: voucher.code
  end
end
