# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Policy.Module70 do
  use Hologram.Entity

  alias Hologram.Test.Fixtures.Policy.Module60
  alias Hologram.Test.Fixtures.Policy.Module70

  attribute :name, :string, optional: true
  attribute :rule, :string, optional: true

  relationship :labels, [Module60]
  relationship :parent, Module70, optional: true
  relationship :peer_holders, [Module70], inverse: peers
  relationship :peers, [Module70]

  allow :read

  allow :create, when: rule == "all" and all(label <- labels, label.blocked == false)
  allow :create, when: rule == "any" and any(label <- labels, label.blocked == true)
  allow :create, when: rule == "none" and none(label <- labels, label.blocked == true)

  allow :create,
    when:
      rule == "peers" and any(peer <- peers, peer.name == "peer") and
        none(holder <- peers.peer_holders, holder.name == "new")

  allow :create, when: rule == "delegated", via: {:update, parent}

  allow :update, when: any(label <- labels, label.blocked == true)
end
