defmodule Hologram.UI.Runtime do
  use Hologram.Component
  alias Hologram.Router.Helpers, as: RouterHelpers

  prop :csp_nonce, :string, default: nil, from_context: {Hologram.Runtime, :csp_nonce}
  prop :initial_page?, :boolean, from_context: {Hologram.Runtime, :initial_page?}
  prop :page_digest, :string, from_context: {Hologram.Runtime, :page_digest}
  prop :page_module, :module, from_context: {Hologram.Runtime, :page_module}
  prop :page_mounted?, :boolean, from_context: {Hologram.Runtime, :page_mounted?}

  # The client render leaves out everything this template renders, so the first render takes it
  # out of the page before it mirrors the page. The inline script removes itself as it runs. The
  # boot data block, the runtime bundle script, the chunk scripts and the page bundle script are
  # removed by #removeBootNodes() in assets/js/hologram.mjs.
  #
  # The inline script also records, from the start, the URLs of the scripts that fail to load and
  # of the ones that finished running, since the document's own scripts can do either before the
  # runtime runs and has listeners of its own (see trackInitialScripts() in
  # assets/js/hologram.mjs). A script's error and load events don't bubble, so they are caught in
  # the capture phase, and a load event never reaches the window.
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

        window.addEventListener("error", function(event) \{
          if (event.target instanceof HTMLScriptElement) \{
            globalThis.Hologram._failedScripts.push(event.target.src);
          \}
        \}, true);

        document.addEventListener("load", function(event) \{
          if (event.target instanceof HTMLScriptElement) \{
            globalThis.Hologram._loadedScripts.push(event.target.src);
          \}
        \}, true);

        document.currentScript.remove();
      </script>
      <hologram-fill name="boot_data" />
      <script async src={asset_path("hologram/runtime.js")}></script>
      <hologram-fill name="chunk_script_tags" />
    {/if}

    {%if !@page_mounted?}
      <script async src={RouterHelpers.page_bundle_path(@page_module, @page_digest)}></script>
    {/if}
    """
  end
end
