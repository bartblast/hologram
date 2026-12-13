defmodule HologramFeatureTests.Entities.Kiosk do
  use Hologram.Entity

  attribute :due, :date, optional: true
  attribute :name, :string
  attribute :opens_at, :time, optional: true

  allow :read

  # Reads both fields through new(...), so the rule reads the changed value where the browser
  # judges it as the server does, and the stored value where the server refuses it, whatever the
  # value's calendar answers: a malformed date or a time in another calendar before the calendar
  # is asked, a well-formed date in one after, since no date column holds it.
  allow :update, when: new(due) == nil and new(opens_at) == nil
end
