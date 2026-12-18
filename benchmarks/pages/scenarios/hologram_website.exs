# The Hologram website's scenario, run with --app <path to the website>: how a run builds the site,
# the pages it measures and the steps it takes on each. See
# bench/hologram_pages_benchmark/scenario.ex for the keys and scenarios/pages.exs for the steps.

%{
  # The site's own build, in the order its deploy runs it: the asset tools, the minified assets
  # and their digests, then the compile, which builds Hologram's bundles.
  build: [["assets.setup"], ["assets.deploy"], ["compile"]],
  pages: []
}
