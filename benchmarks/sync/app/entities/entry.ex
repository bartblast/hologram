defmodule HologramSyncBenchmark.Entities.Entry do
  use Hologram.Entity

  # The rows the read cost case sorts, by this position or by a sequence number, so all three sort
  # keys are integers of the same size.
  attribute :position, :integer
  attribute :title, :string

  allow :read
end
