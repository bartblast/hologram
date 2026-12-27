defmodule Hologram.UI.Runtime do
  use Hologram.Component
  alias Hologram.Router.Helpers, as: RouterHelpers

  prop :csp_nonce, :string, default: nil, from_context: {Hologram, :csp_nonce}
  prop :initial_page?, :boolean, from_context: {Hologram, :initial_page?}
  prop :page_digest, :string, from_context: {Hologram, :page_digest}
  prop :page_module, :module, from_context: {Hologram, :page_module}
  prop :page_mounted?, :boolean, from_context: {Hologram, :page_mounted?}

  # The client render leaves out everything this template renders, so the first render takes it
  # out of the page before it mirrors the page. The inline script removes itself as it runs. The
  # boot data block is removed by BootData.removeBlock() in assets/js/boot_data.mjs. The runtime
  # bundle script, the data model bundle script, the chunk scripts and the page bundle script are
  # removed by InitialScripts.remove() in assets/js/initial_scripts.mjs.
  #
  # The inline script also records, from the start, the URLs of the scripts that fail to load and
  # of the ones that finished running, since the document's own scripts can do either before the
  # runtime runs and has listeners of its own (see InitialScripts.track() in
  # assets/js/initial_scripts.mjs). A script's error and load events don't bubble, so they are
  # caught in the capture phase, and a load event never reaches the window. The runtime removes
  # these listeners and the recorded URLs once it has listeners of its own and has replayed them.
  #
  # It also records the history entry the browser is on as it runs, which is the one the document
  # was loaded for unless the browser left it before, and the last popstate before the runtime
  # listens for them: going between the entries the earlier page pushed fires popstate in a
  # document loaded from history too, and the runtime handles a recorded one once it starts (see
  # takeOverPopstates() in assets/js/back_forward.mjs). The entry's key, where the browser has the
  # Navigation API, tells the runtime whether it is the document's own. The API is read through
  # globalThis, since a bare navigation throws where it doesn't exist.
  @impl Component
  def template do
    ~HOLO"""
    {%if @initial_page? && !@page_mounted?}
      <script>
        globalThis.Hologram ??= \{\};
        globalThis.Hologram._pendingJsInteropActions = [];
        {%if @csp_nonce}globalThis.Hologram.cspNonce = "{@csp_nonce}";{/if}

        globalThis.Hologram.dispatchAction = function(actionName, target, params) \{
          globalThis.Hologram._pendingJsInteropActions.push([actionName, target, params]);
        \}

        globalThis.Hologram._failedScripts = [];
        globalThis.Hologram._loadedScripts = [];

        globalThis.Hologram._recordFailedScript = function(event) \{
          if (event.target instanceof HTMLScriptElement) \{
            globalThis.Hologram._failedScripts.push(event.target.src);
          \}
        \};

        globalThis.Hologram._recordLoadedScript = function(event) \{
          if (event.target instanceof HTMLScriptElement) \{
            globalThis.Hologram._loadedScripts.push(event.target.src);
          \}
        \};

        window.addEventListener("error", globalThis.Hologram._recordFailedScript, true);
        document.addEventListener("load", globalThis.Hologram._recordLoadedScript, true);

        globalThis.Hologram._documentEntry = \{
          href: window.location.href,
          key: globalThis.navigation?.currentEntry?.key,
          pathname: window.location.pathname,
          state: history.state
        \};
        globalThis.Hologram._pendingPopstate = null;

        globalThis.Hologram._recordPopstate = function(event) \{
          globalThis.Hologram._pendingPopstate = \{
            href: window.location.href,
            key: globalThis.navigation?.currentEntry?.key ?? null,
            state: event.state
          \};
        \};

        window.addEventListener("popstate", globalThis.Hologram._recordPopstate);

        document.currentScript.remove();
      </script>
      <hologram-fill name="boot_data" />
      <hologram-fill name="data_model_script_tag" />
      <script async src={asset_path("hologram/runtime.js")}></script>
      <hologram-fill name="chunk_script_tags" />
    {/if}

    {%if !@page_mounted?}
      <script async src={RouterHelpers.page_bundle_path(@page_module, @page_digest)}></script>
    {/if}
    """
  end
end
