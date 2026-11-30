defmodule Hologram.UI.Runtime do
  use Hologram.Component
  alias Hologram.Router.Helpers, as: RouterHelpers

  prop :csp_nonce, :string, default: nil, from_context: {Hologram, :csp_nonce}
  prop :initial_page?, :boolean, from_context: {Hologram, :initial_page?}
  prop :page_digest, :string, from_context: {Hologram, :page_digest}
  prop :page_module, :module, from_context: {Hologram, :page_module}
  prop :page_mounted?, :boolean, from_context: {Hologram, :page_mounted?}

  # The inline script's popstate listener covers the time before the runtime has loaded. A Back in
  # that time leaves this document under another entry's URL, so the runtime reloads instead of
  # booting. A jump to a #fragment fires popstate too, with a null state and the same path and query
  # string, and keeps the document. Only string states are compared, since those are Hologram's
  # entry ids, and an object state arrives as a new clone that never equals the one read here.
  # Each move is judged afresh, so a Back and a Forward that end on this document's own entry keep
  # it.
  #
  # A Back can also come before this script has run. Its popstate is gone by then, so the Navigation
  # API is asked whether the tab is still on the entry the document was loaded into. The entry's key
  # says it, and not its URL, since a script in the head that replaces the URL stays on the entry. A
  # #fragment link clicked by then makes a new entry, with a null state and the same URL, and keeps
  # the document. The runtime is told when the entries say here that the document is the wrong one
  # (_entryMismatch), as a script in the head that pushes an entry looks the same. No later move
  # takes that back, since a page that pushes on each load and then jumps to a #fragment would
  # reload forever. The keys judge the later moves too, where the browser has them. When the tab
  # is on another entry already, the address bar's URL and the state read here are that entry's. So
  # the URL compared is the one the document was loaded for, and any string state counts as another
  # one.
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
        \};

        (function(state, url) \{
          let key;

          const isMissed = function(currentState) \{
            const isOtherEntry = !key || navigation.currentEntry.key !== key;

            return isOtherEntry && (location.pathname + location.search !== url || (typeof currentState === "string" && currentState !== state));
          \};

          try \{
            const entry = navigation.activation.entry;

            if (navigation.currentEntry.key !== entry.key) \{
              const loadedUrl = entry.url && new URL(entry.url);
              url = loadedUrl && loadedUrl.pathname + loadedUrl.search;
              state = null;
            \}

            key = entry.key;
            globalThis.Hologram._entryMismatch = globalThis.Hologram._missedPopstate = isMissed(history.state);
          \} catch \{\}

          globalThis.Hologram._popstateShim = function(event) \{
            globalThis.Hologram._missedPopstate = isMissed(event.state);
          \};
        \})(history.state, location.pathname + location.search);

        addEventListener("popstate", globalThis.Hologram._popstateShim);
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
