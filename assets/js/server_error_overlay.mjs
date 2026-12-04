"use strict";

import ErrorOverlay from "./error_overlay.mjs";

const OVERLAY_ID = "hologram-server-error-overlay";

// The overlay reporting the server exception an error page is shown for. It goes
// over that page and is dismissable, since the error page under it is the app's
// own and works like any other.
//
// The exception arrives already read into lines of toned segments, the way a
// compilation error does (see LiveReload.showErrorOverlay()).
export default class ServerErrorOverlay {
  static hide() {
    ErrorOverlay.hide(OVERLAY_ID);
  }

  static show(lines) {
    ErrorOverlay.show({
      content: lines,
      dismissable: true,
      heading: "Server Error",
      id: OVERLAY_ID,
    });
  }
}
