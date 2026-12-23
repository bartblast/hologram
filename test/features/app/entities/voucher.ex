defmodule HologramFeatureTests.Entities.Voucher do
  use Hologram.Entity

  attribute :code, :string, default: "default-value-kept-on-server", server_only: true
  attribute :expires_on, :date, default: ~D[2031-02-03], server_only: true
  attribute :name, :string

  allow :create
  allow :read

  # The line above already lets everyone read every row. This one puts a compared value in the rules.
  allow :read, when: code == "rule-value-kept-on-server"
end
