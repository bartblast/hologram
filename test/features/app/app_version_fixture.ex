defmodule HologramFeatureTests.AppVersionFixture do
  # Raises in a dependency with a quote in its version and returns the version with the raising frame
  # as text. On the client, format_stacktrace_entry/1 is Elixir's own code, which reads the version
  # with :application.get_key/2, and format_stacktrace/1 is written in JavaScript.
  def quoted_version do
    {:not_raised, QuotedVersion.raise_error(1)}
  rescue
    _error ->
      [frame | _rest] = __STACKTRACE__

      {
        :application.get_key(:quoted_version, :vsn),
        Exception.format_stacktrace_entry(frame),
        Exception.format_stacktrace([frame])
      }
  end
end
