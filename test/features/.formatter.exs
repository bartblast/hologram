[
  import_deps: [:hologram, :phoenix],
  inputs: [
    "*.{ex,exs}",
    "fixture_deps/*/mix.exs",
    "fixture_deps/*/lib/**/*.ex",
    "{app,config,lib,test}/**/*.{ex,exs}"
  ],
  locals_without_parens: [
    assert_client_error: 4,
    assert_js_error: 3
  ]
]
