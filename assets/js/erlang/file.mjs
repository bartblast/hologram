"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Erlang from "./erlang.mjs";
import Erlang_Lists from "./lists.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_File = {
  // Gives the characters of a path that is an atom or a deep list of integers and atoms, as a JS array
  // of numbers, which may not be code points. Returns null for any other term. It's file_name/1 of the
  // file module, apart from binaries.
  // Start _name_chars/1
  "_name_chars/1": (term) => {
    if (!Type.isAtom(term) && !Type.isList(term)) {
      return null;
    }

    // The walk doesn't recurse, as a path can nest deeper than the JS stack allows.
    const pending = [term];
    const chars = [];

    while (pending.length > 0) {
      const item = pending.pop();

      if (Type.isList(item)) {
        const items = Type.listToArray(item);

        // The tail of an improper list can only be an atom.
        if (!Type.isProperList(item) && !Type.isAtom(items.at(-1))) {
          return null;
        }

        // The first item is taken first.
        for (let i = items.length - 1; i >= 0; --i) {
          pending.push(items[i]);
        }
      } else if (Type.isAtom(item)) {
        for (const char of Type.atomToString(item)) {
          chars.push(char.codePointAt(0));
        }
      } else if (Type.isInteger(item)) {
        chars.push(Type.integerToNumber(item));
      } else {
        return null;
      }
    }

    return chars;
  },
  // End _name_chars/1
  // Deps: []

  // Gives the path as a JS string, in which a lone surrogate stands for a byte that isn't valid UTF-8.
  // Returns null for a term that isn't a path without null characters, for which the file module gives
  // badarg.
  // Start _path_text/1
  "_path_text/1": (term) => {
    if (Type.isBinary(term)) {
      const text = Bitstring.toJoinableText(term);

      return text.includes("\0") ? null : text;
    }

    const chars = Erlang_File["_name_chars/1"](term);

    if (
      chars === null ||
      chars.some((char) => char === 0 || !Bitstring.isUnicodeScalarValue(char))
    ) {
      return null;
    }

    return chars.map((char) => String.fromCodePoint(char)).join("");
  },
  // End _path_text/1
  // Deps: [:file._name_chars/1]

  // Gives the bytes of iodata, or null for a term that isn't iodata, for which the file module gives badarg.
  // Start _iodata_bytes/1
  "_iodata_bytes/1": (data) => {
    try {
      return Bitstring.toBytes(Erlang["iolist_to_binary/1"](data));
    } catch (error) {
      // A JavaScript failure, like one to allocate the result, is passed on.
      if (!(error instanceof HologramBoxedError)) {
        throw error;
      }

      return null;
    }
  },
  // End _iodata_bytes/1
  // Deps: [:erlang.iolist_to_binary/1]

  // Encodes the characters with the given code points, one in each byte, with an encoding that
  // _find_encoding/1 gives. The port of the unicode module can do it too, but it's much larger.
  // Start _encode_bytes/2
  "_encode_bytes/2": (bytes, {isLittle, name}) => {
    if (name === "latin1") {
      return bytes;
    }

    if (name === "utf8") {
      const encoded = new Uint8Array(bytes.length * 2);
      let size = 0;

      for (const byte of bytes) {
        if (byte < 0x80) {
          encoded[size++] = byte;
        } else {
          encoded[size++] = 0xc0 | (byte >> 6);
          encoded[size++] = 0x80 | (byte & 0x3f);
        }
      }

      return encoded.subarray(0, size);
    }

    const unitSize = name === "utf16" ? 2 : 4;
    const encoded = new Uint8Array(bytes.length * unitSize);
    const offset = isLittle ? 0 : unitSize - 1;

    for (let i = 0; i < bytes.length; ++i) {
      encoded[i * unitSize + offset] = bytes[i];
    }

    return encoded;
  },
  // End _encode_bytes/2
  // Deps: []

  // Gives the encoding that the modes of file:open/2, a JS array, set for the content, with its name and
  // the byte order. The last one counts, and without one it's latin1. Returns null when one of them is
  // wrong. It's parse_options/1 of the file_io_server module.
  // Start _find_encoding/1
  "_find_encoding/1": (items) => {
    const atomName = (term) =>
      Type.isAtom(term) ? Type.atomToString(term) : null;

    let encoding = {name: "latin1"};

    for (const item of items) {
      let value = item;

      if (Erlang_File["_is_tagged/2"](item, "encoding")) {
        value = Type.tupleGet(item, 1);
      } else if (!["latin1", "unicode"].includes(atomName(item))) {
        continue;
      }

      const hasByteOrder = Type.isTuple(value) && Type.tupleSize(value) === 2;
      const name = atomName(hasByteOrder ? Type.tupleGet(value, 0) : value);

      const byteOrder = hasByteOrder
        ? atomName(Type.tupleGet(value, 1))
        : "big";

      const isValid =
        ["utf16", "utf32"].includes(name) ||
        (!hasByteOrder && ["latin1", "unicode", "utf8"].includes(name));

      if (!isValid || !["big", "little"].includes(byteOrder)) {
        return null;
      }

      encoding = {
        isLittle: byteOrder === "little",
        name: name === "unicode" ? "utf8" : name,
      };
    }

    return encoding;
  },
  // End _find_encoding/1
  // Deps: [:file._is_tagged/2]

  // Checks if an option is a tuple of the given atom and a value.
  // Start _is_tagged/2
  "_is_tagged/2": (term, tag) =>
    Type.isTuple(term) &&
    Type.tupleSize(term) === 2 &&
    Interpreter.isStrictlyEqual(Type.tupleGet(term, 0), Type.atom(tag)),
  // End _is_tagged/2
  // Deps: []

  // Gives the first {error, Reason} of the options, a JS array of terms, or undefined. The BEAM checks
  // options the way it checks paths, so it takes such a tuple for an error and returns it.
  // Start _find_error/1
  "_find_error/1": (items) =>
    items.find((item) => Erlang_File["_is_tagged/2"](item, "error")),
  // End _find_error/1
  // Deps: [:file._is_tagged/2]

  // Gives the first {error, Reason} of the options, a list, or null. The port has to call it before its
  // first await, as it raises for an improper list without such a tuple.
  // Start _check_args/1
  "_check_args/1": (opts) => {
    const items = Type.listToArray(opts);
    const tail = Type.isProperList(opts) ? null : items.pop();

    const error = Erlang_File["_find_error/1"](items);

    if (error !== undefined) {
      return error;
    }

    if (tail !== null) {
      Interpreter.raiseFunctionClauseError("file", "check_args", 1, [tail]);
    }

    return null;
  },
  // End _check_args/1
  // Deps: [:file._find_error/1]

  // Calls the function with the path's text, or gives the error of a path that can't name anything.
  // Start _with_path/2
  "_with_path/2": async (path, fun) => {
    const text = Erlang_File["_path_text/1"](path);

    if (text === null || text === "") {
      const reason = text === null ? "badarg" : "enoent";

      return Type.tuple([Type.atom("error"), Type.atom(reason)]);
    }

    return fun(text);
  },
  // End _with_path/2
  // Deps: [:file._path_text/1]

  // Does the same as _with_path/2, for a function of the file system whose value the BEAM leaves out, so
  // it gives ok in place of {ok, Value}.
  // Start _with_path_status/2
  "_with_path_status/2": async (path, fun) => {
    const result = await Erlang_File["_with_path/2"](path, fun);
    const status = Type.tupleGet(result, 0);

    return Type.atomToString(status) === "ok" ? status : result;
  },
  // End _with_path_status/2
  // Deps: [:file._with_path/2]

  // Raises when what read_file_info is given, with the arity given as a JS number, is an open file, which is
  // a #file_descriptor{} record.
  // TODO: read the info of an open file (#3351).
  // Start _raise_for_open_file/2
  "_raise_for_open_file/2": (term, arity) => {
    if (
      Type.isTuple(term) &&
      Type.tupleSize(term) === 3 &&
      Interpreter.isStrictlyEqual(
        Type.tupleGet(term, 0),
        Type.atom("file_descriptor"),
      )
    ) {
      Interpreter.raiseNotYetPortedError(
        "file",
        "read_file_info",
        arity,
        "an open file",
      );
    }
  },
  // End _raise_for_open_file/2
  // Deps: []

  // Reads the info of a file for read_file_info/2 and read_link_info/2, as there are no links. The name
  // of the one that called it is given as a JS string. The options are a list, maybe an improper one.
  // Start _read_info/3
  "_read_info/3": (functionName, path, opts) => {
    // On the BEAM the public function itself makes the calls below.
    Interpreter.markTailCall();

    const error = (reason) =>
      Type.tuple([Type.atom("error"), Type.atom(reason)]);

    if (Erlang_File["_path_text/1"](path) === null) {
      return Promise.resolve(error("badarg"));
    }

    // Any path works the same with and without the raw option, but an improper list raises here.
    Erlang_Lists["member/2"](Type.atom("raw"), opts);

    // The first time option counts, as in prim_file:proplist_get_value/3.
    const items = Type.listToArray(opts);
    const tail = Type.isProperList(opts) ? null : items.pop();

    const option = items.find(
      (item) =>
        Interpreter.isStrictlyEqual(item, Type.atom("time")) ||
        (Type.isTuple(item) &&
          Type.tupleSize(item) === 2 &&
          Interpreter.isStrictlyEqual(
            Type.tupleGet(item, 0),
            Type.atom("time"),
          )),
    );

    if (option === undefined && tail !== null) {
      Interpreter.raiseFunctionClauseError(
        "prim_file",
        "proplist_get_value",
        3,
        [Type.atom("time"), tail, Type.atom("local")],
        {module: "prim_file", function: functionName, arityOrArgs: 2},
      );
    }

    let timeType = Type.atom("local");

    if (option !== undefined) {
      timeType = Type.isTuple(option)
        ? Type.tupleGet(option, 1)
        : Type.boolean(true);
    }

    const timeTypeName = Type.isAtom(timeType)
      ? Type.atomToString(timeType)
      : null;

    return Erlang_File["_with_path/2"](path, async (text) => {
      const result = await ERTS.fileSystem.info(text);
      const [status, info] = Type.tupleToArray(result);

      if (Type.atomToString(status) === "error" || timeTypeName === "posix") {
        return result;
      }

      if (timeTypeName !== "local" && timeTypeName !== "universal") {
        return error("badarg");
      }

      const fields = Type.tupleToArray(info).map((field, index) => {
        // The times of the last access, modification and change.
        if (index < 4 || index > 6) {
          return field;
        }

        const time = Erlang["posixtime_to_universaltime/1"](field);

        return timeTypeName === "local"
          ? Erlang["universaltime_to_localtime/1"](time)
          : time;
      });

      return Type.tuple([status, Type.tuple(fields)]);
    });
  },
  // End _read_info/3
  // Deps: [:erlang.posixtime_to_universaltime/1, :erlang.universaltime_to_localtime/1, :file._path_text/1, :file._with_path/2, :lists.member/2]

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

  // Start altname/1
  // Only Windows has short names of files.
  "altname/1": async (path) => {
    const reason =
      Erlang_File["_path_text/1"](path) === null ? "badarg" : "enotsup";

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End altname/1
  // Deps: [:file._path_text/1]

  // The only way to OTP's file server, so the functions that go through it and have no port of their
  // own raise here. Compiling it would add over 100 KB (Brotli) to the page.
  // TODO: open files without the raw mode (#3351).
  // Start call/2
  "call/2": (command, args) => {
    const functionName = Type.atomToString(command);

    if (functionName === "open") {
      Interpreter.raiseNotYetPortedError(
        "file",
        "open",
        2,
        "files opened without the :raw mode, as File.open/2 and the :encoding option of File.stream!/3 do",
      );
    }

    // A command has the name and the arguments of its function, and copy/3 adds the modes of both files.
    const arity = functionName === "copy" ? 3 : Type.listToArray(args).length;

    Interpreter.raiseNotYetPortedError("file", functionName, arity);
  },
  // End call/2
  // Deps: []

  // Start del_dir/1
  "del_dir/1": (path) =>
    Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.deleteDirectory(text),
    ),
  // End del_dir/1
  // Deps: [:file._with_path_status/2]

  // Start delete/1
  "delete/1": (path) =>
    Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.deleteFile(text),
    ),
  // End delete/1
  // Deps: [:file._with_path_status/2]

  // Start delete/2
  "delete/2": (path, opts) => {
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("file", "delete", 2, [path, opts]);
    }

    const error = Erlang_File["_check_args/1"](opts);

    if (error !== null) {
      return Promise.resolve(error);
    }

    return Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.deleteFile(text),
    );
  },
  // End delete/2
  // Deps: [:file._check_args/1, :file._with_path_status/2]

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
  "get_cwd/0": () =>
    Type.tuple([Type.atom("ok"), Type.charlist(ERTS.workingDirectory)]),
  // End get_cwd/0
  // Deps: []

  // Start get_cwd/1
  // Only Windows has drives.
  "get_cwd/1": (drive) => {
    const chars = Erlang_File["_name_chars/1"](drive);

    const isLetter = (char) =>
      (char >= 65 && char <= 90) || (char >= 97 && char <= 122);

    let reason = "einval";

    if (chars === null || chars.length === 0) {
      reason = "badarg";
    } else if (chars.length === 2 && isLetter(chars[0]) && chars[1] === 58) {
      reason = "enotsup";
    }

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End get_cwd/1
  // Deps: [:file._name_chars/1]

  // Start list_dir/1
  "list_dir/1": (path) =>
    Erlang_File["_with_path/2"](path, (text) =>
      ERTS.fileSystem.listDirectory(text),
    ),
  // End list_dir/1
  // Deps: [:file._with_path/2]

  // Start list_dir_all/1
  // The same as list_dir/1, since each name in the client's file system is valid Unicode.
  "list_dir_all/1": (path) =>
    Erlang_File["_with_path/2"](path, (text) =>
      ERTS.fileSystem.listDirectory(text),
    ),
  // End list_dir_all/1
  // Deps: [:file._with_path/2]

  // Start make_dir/1
  "make_dir/1": (path) =>
    Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.makeDirectory(text),
    ),
  // End make_dir/1
  // Deps: [:file._with_path_status/2]

  // Start make_link/2
  // The client has no links, so it gives enotsup for any two paths, like a file system without them. It
  // doesn't look whether there is anything at either path.
  // TODO: make the link, once the client has links (#3188).
  "make_link/2": async (existing, link) => {
    const texts = [existing, link].map((path) =>
      Erlang_File["_path_text/1"](path),
    );

    let reason = "enotsup";

    if (texts.includes(null)) {
      reason = "badarg";
    } else if (texts.includes("")) {
      reason = "enoent";
    }

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End make_link/2
  // Deps: [:file._path_text/1]

  // Start make_symlink/2
  // TODO: make the link, once the client has links (#3188).
  "make_symlink/2": (target, link) => Erlang_File["make_link/2"](target, link),
  // End make_symlink/2
  // Deps: [:file.make_link/2]

  // Start native_name_encoding/0
  "native_name_encoding/0": () => Type.atom("utf8"),
  // End native_name_encoding/0
  // Deps: []

  // Start read_file/1
  "read_file/1": (path) =>
    Erlang_File["_with_path/2"](path, (text) => ERTS.fileSystem.readFile(text)),
  // End read_file/1
  // Deps: [:file._with_path/2]

  // Start read_file/2
  "read_file/2": (path, opts) => {
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("file", "read_file", 2, [
        path,
        opts,
      ]);
    }

    const error = Erlang_File["_check_args/1"](opts);

    if (error !== null) {
      return Promise.resolve(error);
    }

    return Erlang_File["_with_path/2"](path, (text) =>
      ERTS.fileSystem.readFile(text),
    );
  },
  // End read_file/2
  // Deps: [:file._check_args/1, :file._with_path/2]

  // Start read_file_info/1
  // No file is open with a process on the client, so a PID isn't one.
  "read_file_info/1": (path) => {
    Erlang_File["_raise_for_open_file/2"](path, 1);

    return Erlang_File["_read_info/3"]("read_file_info", path, Type.list());
  },
  // End read_file_info/1
  // Deps: [:file._raise_for_open_file/2, :file._read_info/3]

  // Start read_file_info/2
  "read_file_info/2": (path, opts) => {
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("file", "read_file_info", 2, [
        path,
        opts,
      ]);
    }

    Erlang_File["_raise_for_open_file/2"](path, 2);

    return Erlang_File["_read_info/3"]("read_file_info", path, opts);
  },
  // End read_file_info/2
  // Deps: [:file._raise_for_open_file/2, :file._read_info/3]

  // Start read_link/1
  // The client has no links, so nothing that a path leads to is one. It doesn't look whether there is
  // anything, as code that can't wait calls it too, like Path.safe_relative/2 in a template. So a path
  // that leads nowhere gives einval, not enoent, enotdir or enametoolong.
  // TODO: read the link, once the client has links (#3188).
  "read_link/1": (path) => {
    const text = Erlang_File["_path_text/1"](path);
    let reason = "einval";

    if (text === null) {
      reason = "badarg";
    } else if (text === "" || !text.isWellFormed()) {
      reason = "enoent";
    }

    return Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End read_link/1
  // Deps: [:file._path_text/1]

  // Start read_link_all/1
  "read_link_all/1": (path) => Erlang_File["read_link/1"](path),
  // End read_link_all/1
  // Deps: [:file.read_link/1]

  // Start read_link_info/1
  "read_link_info/1": (path) =>
    Erlang_File["_read_info/3"]("read_link_info", path, Type.list()),
  // End read_link_info/1
  // Deps: [:file._read_info/3]

  // Start read_link_info/2
  "read_link_info/2": (path, opts) => {
    if (!Type.isList(opts)) {
      Interpreter.raiseFunctionClauseError("file", "read_link_info", 2, [
        path,
        opts,
      ]);
    }

    return Erlang_File["_read_info/3"]("read_link_info", path, opts);
  },
  // End read_link_info/2
  // Deps: [:file._read_info/3]

  // Start set_cwd/1
  "set_cwd/1": (path) => {
    // The BEAM has a reason of its own for a binary that isn't valid UTF-8.
    if (Type.isBinary(path) && Bitstring.toText(path) === false) {
      return Promise.resolve(
        Type.tuple([Type.atom("error"), Type.atom("no_translation")]),
      );
    }

    return Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.setWorkingDirectory(text),
    );
  },
  // End set_cwd/1
  // Deps: [:file._with_path_status/2]

  // Start write_file/2
  "write_file/2": (path, data) => {
    const bytes = Erlang_File["_iodata_bytes/1"](data);

    if (bytes === null) {
      // A path that can't be one gives badarg too, so it doesn't matter which is checked first.
      return Promise.resolve(
        Type.tuple([Type.atom("error"), Type.atom("badarg")]),
      );
    }

    return Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.writeFile(text, bytes),
    );
  },
  // End write_file/2
  // Deps: [:file._iodata_bytes/1, :file._with_path_status/2]

  // Start write_file/3
  "write_file/3": (path, data, modes) => {
    if (!Type.isList(modes)) {
      Interpreter.raiseFunctionClauseError("file", "write_file", 3, [
        path,
        data,
        modes,
      ]);
    }

    const error = (reason) =>
      Promise.resolve(Type.tuple([Type.atom("error"), Type.atom(reason)]));

    // It raises for an improper list, unless it finds the mode before the tail.
    const isRaw = Type.isTrue(
      Erlang_Lists["member/2"](Type.atom("raw"), modes),
    );

    const bytes = Erlang_File["_iodata_bytes/1"](data);

    if (bytes === null) {
      return error("badarg");
    }

    // The modes that the BEAM opens the file with.
    const openModes = Type.cons(
      Type.atom("binary"),
      Type.cons(Type.atom("write"), modes),
    );

    const items = Type.listToArray(modes);
    const isProper = Type.isProperList(modes);

    if (!isProper) {
      // The last item is the improper tail, not an option.
      items.pop();
    }

    const hasMode = (...names) =>
      items.some(
        (item) => Type.isAtom(item) && names.includes(Type.atomToString(item)),
      );

    const isRam = hasMode("ram");
    const caller = {module: "file", function: "do_write_file", arityOrArgs: 3};

    // On the BEAM file:open/2 looks for the ram mode with lists:member/2.
    if (!isRam && !isProper) {
      Interpreter.raiseBifError(
        "badarg",
        "lists",
        "member",
        [Type.atom("ram"), openModes],
        undefined,
        null,
        [{module: "file", function: "open", arityOrArgs: 2}, caller],
      );
    }

    if (isRaw && isRam) {
      Interpreter.raiseBifError(
        "badarg",
        "file",
        "open",
        [path, openModes],
        null,
        null,
        caller,
      );
    }

    // From here on the list is proper, as an improper one gets past the first lookup only with raw.

    // The BEAM writes to memory and drops it. It takes the path for the first content of that memory.
    if (isRam) {
      const isValid =
        items.every(
          (item) =>
            Type.isAtom(item) &&
            ["binary", "ram", "read", "write"].includes(
              Type.atomToString(item),
            ),
        ) && Erlang_File["_iodata_bytes/1"](path) !== null;

      return isValid ? Promise.resolve(Type.atom("ok")) : error("badarg");
    }

    // With raw the bytes are written as they are.
    let encoding = {name: "latin1"};

    if (!isRaw) {
      if (!Type.isBinary(path) && Erlang_File["_name_chars/1"](path) === null) {
        return error("badarg");
      }

      const errorMode = Erlang_File["_find_error/1"](items);

      if (errorMode !== undefined) {
        return Promise.resolve(errorMode);
      }

      encoding = Erlang_File["_find_encoding/1"](items);

      if (encoding === null) {
        return error("badarg");
      }
    }

    const compressionModes = items.filter(
      (item) =>
        Erlang_File["_is_tagged/2"](item, "zstd") ||
        (Type.isAtom(item) &&
          ["compressed", "compressed_one"].includes(Type.atomToString(item))),
    );

    if (compressionModes.length > 0) {
      if (hasMode("append", "read")) {
        return error("einval");
      }

      const [mode] = compressionModes;

      // The process that compresses on the BEAM has no clause for these. It takes compressed_one only for
      // reading.
      if (compressionModes.length > 1 || hasMode("compressed_one")) {
        return error("function_clause");
      }

      if (Type.isTuple(mode)) {
        if (!Type.isMap(Type.tupleGet(mode, 1))) {
          return error("badarg");
        }

        // Browsers can't make zstd, and an encoder would be too large for the bundle.
        Interpreter.raiseNotYetPortedError(
          "file",
          "write_file",
          3,
          "files compressed with zstd",
        );
      }
    }

    // The mode is there to read a folder, so the system refuses it for writing, whatever the path is.
    if (hasMode("directory")) {
      return error(
        Erlang_File["_path_text/1"](path) === null ? "badarg" : "einval",
      );
    }

    return Erlang_File["_with_path_status/2"](path, (text) =>
      ERTS.fileSystem.writeFile(
        text,
        Erlang_File["_encode_bytes/2"](bytes, encoding),
        {
          append: hasMode("append"),
          compressed: compressionModes.length > 0,
          exclusive: hasMode("exclusive"),
          keep: hasMode("read"),
        },
      ),
    );
  },
  // End write_file/3
  // Deps: [:file._encode_bytes/2, :file._find_encoding/1, :file._find_error/1, :file._iodata_bytes/1, :file._is_tagged/2, :file._name_chars/1, :file._path_text/1, :file._with_path_status/2, :lists.member/2]
};

export default Erlang_File;
