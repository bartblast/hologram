"use strict";

// The vendored snabbdom, which the runtime loads through the renderer, reads window when it loads
// (modules/style.js), and it's kept as it ships. The compiled code runner imports this file before
// the runtime, so the runtime loads under node without jsdom.
globalThis.window ??= globalThis;
