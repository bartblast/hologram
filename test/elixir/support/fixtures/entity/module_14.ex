# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Entity.Module14 do
  use Hologram.Entity, user: true

  alias Hologram.Test.Fixtures.Job.Module5, as: JobModule5

  attribute :email, :string
  attribute :password_hash, :string, optional: true, server_only: true

  relationship :jobs, [JobModule5], inverse: actor

  derived :job_count, :integer, fn jobs -> count(jobs) end

  allow :read, when: id == user_id()
end
