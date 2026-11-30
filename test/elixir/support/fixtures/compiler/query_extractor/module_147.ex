# credo:disable-for-this-file Credo.Check.Readability.Specs
defmodule Hologram.Test.Fixtures.Compiler.QueryExtractor.Module147 do
  # A query builder given a struct, whose server-only attribute bounds the query.

  import Hologram.Query

  def bounded(messages, report) do
    limit = if report.reviewed, do: 1, else: 2

    take(messages, ^limit)
  end
end
