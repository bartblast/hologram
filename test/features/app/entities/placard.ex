defmodule HologramFeatureTests.Entities.Placard do
  use Hologram.Entity

  # Text needs at least 1 character unless the attribute says otherwise, so heading and subtitle
  # refuse an empty string without declaring a length rule, and footnote opts out with min_length: 0.
  attribute :footnote, :string, min_length: 0
  attribute :heading, :string
  attribute :subtitle, :string, optional: true

  allow :create
  allow :read
end
