[
  import_deps: [:hologram, :phoenix],
  inputs: ["*.{ex,exs}", "{app,config,lib,test}/**/*.{ex,exs}"],
  # TODO: remove once the Hologram dep ref points at a commit with Hologram.ErrorPage, which exports it.
  locals_without_parens: [status: 1]
]
