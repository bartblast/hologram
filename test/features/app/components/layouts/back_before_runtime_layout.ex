defmodule HologramFeatureTests.Components.BackBeforeRuntimeLayout do
  use Hologram.Component

  alias Hologram.UI.Runtime
  alias HologramFeatureTests.Components.CommonLayoutStyles
  alias HologramFeatureTestsWeb.Plugs.SlowHeadScript

  # A test arms the inline script through `sessionStorage` and reloads the page with the script
  # below it held back. The browser runs the rest of the document, the runtime's inline script
  # first, only when the held script has arrived, so the Back is done by then. The driver runs no
  # command while the document loads, so the script is what presses Back. It also records, by the
  # time the document is left, whether a page was mounted in it and whether the runtime's inline
  # script found the Back done already, rather than heard its popstate.
  def template do
    ~HOLO"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <script>
          {%raw}
            (() => {
              const armed = sessionStorage.getItem("history_url_back_before_runtime");

              if (armed === null) {
                return;
              }

              sessionStorage.removeItem("history_url_back_before_runtime");

              addEventListener("pagehide", () => {
                sessionStorage.setItem(
                  "history_url_back_before_runtime_found",
                  globalThis.Hologram?._entryMismatch === true
                );

                sessionStorage.setItem(
                  "history_url_back_before_runtime_mounted",
                  (globalThis.Hologram?.mountedPage ?? null) !== null
                );
              });

              history.back();
            })();
          {/raw}
        </script>
        <script src={SlowHeadScript.path()}></script>
        <Runtime />
        <CommonLayoutStyles />
      </head>
      <body>
        <slot />
      </body>
    </html>
    """
  end
end
