# Script to generate the regex Unicode data that the JavaScript tests run with, from the PCRE2 of the
# running OTP.
#
# Run it from the repo root: mix run --no-start scripts/regex_unicode/generate_fixture.exs

alias Hologram.Compiler.RegexUnicode

output_file = "test/javascript/support/fixtures/regex_unicode_data.json"

groups =
  RegexUnicode.build()
  |> RegexUnicode.literals()
  |> Enum.map_join(",", fn {id, json} -> ~s("#{id}":#{json}) end)

File.write!(output_file, "{#{groups}}\n")

IO.puts("Fixture written to #{output_file}")
