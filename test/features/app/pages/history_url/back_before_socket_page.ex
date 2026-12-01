defmodule HologramFeatureTests.HistoryUrl.BackBeforeSocketPage do
  use Hologram.Page

  route "/history-url/back-before-socket"

  layout HologramFeatureTests.Components.DefaultLayout

  # A test arms this script through `sessionStorage` and reloads the page with its bundle held
  # back. The driver waits for that held bundle before it runs another command, so the script is
  # what presses Back: as the runtime makes its socket, when it has taken Back and Forward over from
  # the document's inline listener, and before the page mounts. The runtime isn't told that the
  # socket opened until a second after the popstate, which leaves it time to find the socket not
  # open, and is less than it waits for one.
  def template do
    ~HOLO"""
    <h1 id="back_before_socket_title">History URL / Back Before Socket Page</h1>
    <script>
      {%raw}
        (() => {
          const armed = sessionStorage.getItem("history_url_back_before_socket");

          if (armed === null) {
            return;
          }

          sessionStorage.removeItem("history_url_back_before_socket");

          globalThis.__thisPageLoad = "held";

          const isReleased = new Promise((resolve) => {
            addEventListener(
              "popstate",
              () => {
                globalThis.__mountedBeforeBack = (globalThis.Hologram.mountedPage ?? null) !== null;
                setTimeout(resolve, 1000);
              },
              {capture: true, once: true}
            );
          });

          const NativeWebSocket = globalThis.WebSocket;

          globalThis.WebSocket = class extends NativeWebSocket {
            constructor(...args) {
              super(...args);

              globalThis.WebSocket = NativeWebSocket;
              history.back();
            }

            set onopen(handler) {
              super.onopen = async (event) => {
                await isReleased;
                handler(event);
              };
            }
          };
        })();
      {/raw}
    </script>
    """
  end
end
