# credo:disable-for-this-file Credo.Check.Readability.Specs
# A job type that declares no policies at all - server-side work, which no acting user may
# enqueue without claiming the server's own authority. It sets how many of its jobs run at once
# and how long a run may take. A key holds its server-only default, so a second job with the same
# label is refused over a value nobody gave.
defmodule Hologram.Test.Fixtures.Job.Module2 do
  use Hologram.Job, max_concurrency: [per_node: 1], timeout: 5_000

  attribute :label, :string, optional: true
  attribute :token, :string, default: "token-default", server_only: true

  unique [label, token]

  @impl Hologram.Job
  def run(_job), do: :ok
end
