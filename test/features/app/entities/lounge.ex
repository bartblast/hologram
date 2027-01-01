defmodule HologramFeatureTests.Entities.Lounge do
  use Hologram.Entity

  alias HologramFeatureTests.Entities.Remark

  attribute :name, :string

  relationship :remarks, [Remark], inverse: lounge

  derived :remark_count, :integer, fn remarks -> count(remarks) end

  role :member

  allow :read
end
