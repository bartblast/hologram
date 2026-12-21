"use strict";

import Bitstring from "../bitstring.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_File = {
  // Tells whether the term is a path: a binary, an atom, or a deep list of code points and atoms,
  // without null characters.
  // TODO: remove it if read_file_info/1 and read_link/1 go back to their compiled form (#1532).
  // Start _is_path/1
  "_is_path/1": (term) => {
    if (Type.isBinary(term)) {
      return !Bitstring.toBytes(term).includes(0);
    }

    if (!Type.isAtom(term) && !Type.isList(term)) {
      return false;
    }

    // The walk doesn't recurse, as a path can nest deeper than the JS stack allows.
    const pending = [term];

    while (pending.length > 0) {
      const item = pending.pop();

      if (Type.isList(item)) {
        const items = Type.listToArray(item);

        // The tail of an improper list can only be an atom.
        if (!Type.isProperList(item) && !Type.isAtom(items.at(-1))) {
          return false;
        }

        for (const nestedItem of items) {
          pending.push(nestedItem);
        }
      } else if (Type.isAtom(item)) {
        if (Type.atomToString(item).includes("\0")) {
          return false;
        }
      } else if (Type.isInteger(item)) {
        const codePoint = Type.integerToNumber(item);

        if (codePoint === 0 || !Bitstring.isUnicodeScalarValue(codePoint)) {
          return false;
        }
      } else {
        return false;
      }
    }

    return true;
  },
  // End _is_path/1
  // Deps: []

  // Start get_cwd/0
  // The browser has no file system yet, so it has no working directory either.
  // TODO: give the client's working directory, once it has a file system (#1532).
  "get_cwd/0": () => Type.tuple([Type.atom("error"), Type.atom("enoent")]),
  // End get_cwd/0
  // Deps: []

  // Start native_name_encoding/0
  "native_name_encoding/0": () => Type.atom("utf8"),
  // End native_name_encoding/0
  // Deps: []

  // Start read_file_info/1
  // The browser has no file system yet, so no path exists.
  // TODO: read the info from the client's file system, once it has one (#1532).
  "read_file_info/1": (filename) => {
    const reason = Erlang_File["_is_path/1"](filename) ? "enoent" : "badarg";

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End read_file_info/1
  // Deps: [:file._is_path/1]

  // Start read_link/1
  // The browser has no file system yet, so no path exists.
  // TODO: read the link from the client's file system, once it has one (#1532).
  "read_link/1": (filename) => {
    const reason = Erlang_File["_is_path/1"](filename) ? "enoent" : "badarg";

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End read_link/1
  // Deps: [:file._is_path/1]
};

export default Erlang_File;
