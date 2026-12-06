defmodule HologramFeatureTests.Entities.Badge do
  use Hologram.Entity

  # Two keys that differ only in how they treat nil. A holder has one badge without a team, as nil
  # counts like any other value in a key. The number opts out: any number of a holder's badges may
  # have none. The allow lines are bare, so any visitor may write - what is under test is the
  # keys, not the policies.
  attribute :holder, :string
  attribute :number, :integer, optional: true
  attribute :team, :string, optional: true

  unique [holder, team]
  unique [holder, number], when: number != nil

  allow :create
  allow :read
  allow :update
end
