"use strict";

import {
  firstCodeUnit,
  isStartOptimized,
  knownStarts,
  startFlags,
} from "./regex_crlf_starts.mjs";
import {ERTS} from "./regex_deps.mjs";

// Returns the given tree of a Unicode pattern with \C or a UTF verb, with a start option in front
// when PCRE2 skips the starts inside a character. It's worked out here so that the engine, which
// more pages download, only reads it. No verb has the option's name, which is the setting that
// startOptionSettings() reads it into. The settings are the ones in effect, after the pattern's
// start options.
//
// After a match that ends inside a character, which takes a \C, the next run starts there. With a
// UTF verb and no unicode option, the run after an empty match can start inside one too, see
// RegexEngine.matchGlobal(). When PCRE2 knows what a match can start with, it jumps to the next
// character, since what's left of this one can't be the start of any. So \S\C matches once in
// "€€", though the \S could take the rest of the first €. It's a start optimization, copied on
// purpose to match the server.
//
// WARNING: must give the same tree as Hologram.Regex.TornStarts.put/3.
export function putTornStarts(ast, opts, settings) {
  const items = ERTS.regex.listItems(ast);
  if (!isStartOptimized(items, opts)) return ast;

  const flags = startFlags(opts, settings);

  // No character starts with a byte that comes later in one, so it doesn't matter which bytes a
  // match can start with
  const isSkipped =
    typeof firstCodeUnit(ast, flags) === "number" ||
    knownStarts(ast, flags) !== null;

  return isSkipped
    ? {
        type: "concatenation",
        items: [
          {type: "startOption", name: "skipsTornStart", value: null},
          ...items,
        ],
      }
    : ast;
}
