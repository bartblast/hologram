"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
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

  // Gives the result of format_error/1 for a reason with a line, from the text that the format_error/1
  // of the reason's module gave. The scheduler's block for format_error/1 calls it too.
  // Start _join_line/2
  "_join_line/2": (reason, text) => {
    const chars = Type.isAtom(text)
      ? Type.charlist(Type.atomToString(text))
      : Erlang_File["_text_to_chars/1"](text);

    // On the BEAM io_lib:format/2 raises it.
    if (chars === null) {
      Interpreter.raiseBifError(
        "badarg",
        "file",
        "format_error",
        [reason],
        null,
      );
    }

    const [line] = Type.tupleToArray(reason);

    // As in io_lib:format/2, the characters of an atom go straight into the list, and any other text
    // is one item of it.
    return Type.list([
      Erlang_File["_write_term/1"](line),
      ...Type.listToArray(Type.charlist(": ")),
      ...(Type.isAtom(text) ? Type.listToArray(chars) : [chars]),
    ]);
  },
  // End _join_line/2
  // Deps: [:file._text_to_chars/1, :file._write_term/1]

  // Gives the text the way ~ts prints a binary or a list in io_lib:format/2: as a charlist that nests
  // other lists the way the text does. Returns null for a text ~ts can't print.
  // Start _text_to_chars/1
  "_text_to_chars/1": (text) => {
    // A binary that isn't valid UTF-8 is printed byte by byte.
    const binaryToChars = (binary) => {
      const string = Bitstring.toText(binary);

      return string === false
        ? Type.list(
            Array.from(Bitstring.toBytes(binary), (byte) => Type.integer(byte)),
          )
        : Type.charlist(string);
    };

    if (!Type.isBinary(text) && !Type.isList(text)) {
      return null;
    }

    // The walk doesn't recurse, as a text can nest deeper than the JS stack allows. An entry is an
    // item to convert, or a function that builds a list once its items are converted.
    const pending = [text];
    const converted = [];

    while (pending.length > 0) {
      const entry = pending.pop();

      if (typeof entry === "function") {
        entry();
      } else if (Type.isBinary(entry)) {
        converted.push(binaryToChars(entry));
      } else if (Type.isList(entry)) {
        let items = Type.listToArray(entry);

        if (!Type.isProperList(entry)) {
          const tail = items.at(-1);

          if (!Type.isBinary(tail)) {
            return null;
          }

          // The characters of a binary tail continue the list.
          items = items
            .slice(0, -1)
            .concat(Type.listToArray(binaryToChars(tail)));
        }

        pending.push(() => {
          // The last item is converted first.
          const chars = converted.splice(converted.length - items.length);
          converted.push(Type.list(chars.reverse()));
        });

        for (const item of items) {
          pending.push(item);
        }
      } else if (Type.isInteger(entry) && entry >= 0) {
        // ~ts lets through integers that aren't code points.
        converted.push(entry);
      } else {
        return null;
      }
    }

    return converted[0];
  },
  // End _text_to_chars/1
  // Deps: []

  // Writes a term the way ~w does in io_lib:format/2: as a charlist that nests other lists the way
  // io_lib:write/1 nests them.
  // A map with atom keys, like a struct, or with more than 32 keys can be written in another order
  // than on the BEAM, since it's written in the client's key order.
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

  // Ported for the bundle size: compiled, it brings in io_lib:format/2, which only the reasons with a
  // line need, to every page that can raise a File.Error.
  // Start format_error/1
  "format_error/1": (reason) => {
    const atomName = (term) =>
      Type.isAtom(term) ? Type.atomToString(term) : null;

    const fixedTexts = {
      badarg: "bad argument",
      system_limit: "a system limit was hit, probably not enough ports",
      terminated: "the file server process is terminated",
    };

    const reasonName = atomName(reason);

    if (reasonName !== null && Object.hasOwn(fixedTexts, reasonName)) {
      return Type.charlist(fixedTexts[reasonName]);
    }

    if (!Type.isTuple(reason) || Type.tupleSize(reason) !== 3) {
      Interpreter.markTailCall();

      return Interpreter.moduleProxy(Type.atom("erl_posix_msg"))["message/1"](
        reason,
      );
    }

    const [line, module, error] = Type.tupleToArray(reason);
    const write = Erlang_File["_write_term/1"];

    // Joins the parts the way io_lib:format/2 does: a string's characters go straight into the list,
    // and a term is one item of it.
    const join = (...parts) =>
      Type.list(
        parts.flatMap((part) =>
          typeof part === "string"
            ? Type.listToArray(Type.charlist(part))
            : [part],
        ),
      );

    if (atomName(module) === "file") {
      if (atomName(error) === "undefined_script") {
        return Type.charlist("no value returned from script");
      }

      const errorSize = Type.isTuple(error) ? Type.tupleSize(error) : 0;

      if (errorSize === 2 || errorSize === 3) {
        const items = Type.tupleToArray(error).map((item) => write(item));
        const stacktrace = items.at(-1);
        const cause = errorSize === 3 ? [items[0], ":", items[1]] : [items[0]];

        return join(
          write(line),
          ": evaluation failed with reason ",
          ...cause,
          " and stacktrace ",
          stacktrace,
        );
      }
    }

    // A port can't pause, so the module's function can't wait here. Pausable code enters the
    // scheduler's block for format_error/1 instead, which lets it wait.
    const text = Interpreter.applySync(
      module,
      Type.atom("format_error"),
      Type.list([error]),
    );

    return Erlang_File["_join_line/2"](reason, text);
  },
  // End format_error/1
  // Deps: [:erl_posix_msg.message/1, :file._join_line/2, :file._write_term/1]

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
