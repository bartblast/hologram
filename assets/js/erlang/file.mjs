"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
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

  // Writes a term the way ~w does in io_lib:format/2: as a charlist that nests other lists the way
  // io_lib:write/1 nests them.
  // A map with more than 32 keys is written in the client's key order, not in the BEAM's hash order.
  // Start _write_term/1
  "_write_term/1": (term) => {
    const comma = Type.integer(44);

    const enclose = (opening, items, closing) =>
      Type.list([
        ...Type.listToArray(Type.charlist(opening)),
        Type.list(items),
        ...Type.listToArray(Type.charlist(closing)),
      ]);

    const separate = (items) =>
      items.flatMap((item, index) => (index === 0 ? [item] : [comma, item]));

    const writeBitstring = (bitstring) => {
      const leftoverBitCount = Bitstring.leftoverBitCount(bitstring);
      const values = Array.from(Bitstring.toBytes(bitstring));

      if (leftoverBitCount > 0) {
        values.push(values.pop() >>> (8 - leftoverBitCount));
      }

      const items = separate(
        values.map((value) => Type.charlist(String(value))),
      );

      if (leftoverBitCount > 0) {
        items.push(Type.integer(58), Type.charlist(String(leftoverBitCount)));
      }

      return enclose("<<", items, ">>");
    };

    // The walk doesn't recurse, as a term can nest deeper than the JS stack allows. An entry is a
    // term to write, or a function that builds the text of a container once its items are written.
    const pending = [term];
    const written = [];

    const writeItems = (items, build) => {
      pending.push(() => {
        // The last item is written first.
        const texts = written.splice(written.length - items.length).reverse();
        written.push(build(texts));
      });

      for (const item of items) {
        pending.push(item);
      }
    };

    while (pending.length > 0) {
      const entry = pending.pop();

      if (typeof entry === "function") {
        entry();
      } else if (Type.isBitstring(entry)) {
        written.push(writeBitstring(entry));
      } else if (Type.isNonemptyList(entry)) {
        writeItems(Type.listToArray(entry), (texts) => {
          const items = separate(texts);

          if (!Type.isProperList(entry)) {
            items[items.length - 2] = Type.integer(124);
          }

          return enclose("[", items, "]");
        });
      } else if (Type.isTuple(entry) && Type.tupleSize(entry) > 0) {
        writeItems(Type.tupleToArray(entry), (texts) =>
          enclose("{", separate(texts), "}"),
        );
      } else if (Type.isMap(entry) && Type.mapSize(entry) > 0) {
        writeItems(Type.mapEntries(entry).flat(), (texts) => {
          const pairs = [];

          for (let i = 0; i < texts.length; i += 2) {
            pairs.push(
              Type.list([texts[i], Type.charlist(" => "), texts[i + 1]]),
            );
          }

          return enclose("#{", separate(pairs), "}");
        });
      } else if (Type.isNativeRecord(entry)) {
        const names = [
          Type.nativeRecordModule(entry),
          Type.nativeRecordName(entry),
          ...Type.nativeRecordFieldNames(entry),
        ];

        writeItems(
          [...names, ...Type.nativeRecordValues(entry)],
          ([module, name, ...texts]) => {
            const fieldCount = texts.length / 2;

            const fields = texts
              .slice(0, fieldCount)
              .flatMap((fieldName, index) => [
                ...(index === 0 ? [] : [Type.charlist(",")]),
                fieldName,
                Type.charlist(" = "),
                texts[fieldCount + index],
              ]);

            return Type.list([
              Type.integer(35),
              module,
              Type.integer(58),
              name,
              Type.integer(123),
              Type.list(fields),
              Type.integer(125),
            ]);
          },
        );
      } else {
        // ~p writes a term that holds no other terms the way ~w does.
        const text = ERTS.erlangTermPrinter.printAfter("", entry);
        written.push(Type.charlist(text));
      }
    }

    return written[0];
  },
  // End _write_term/1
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
