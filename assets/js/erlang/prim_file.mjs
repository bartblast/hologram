"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// These are functions the BEAM has in C, for files that are open for reading. The module's other functions
// are compiled, and they turn a raised badarg into {error, badarg}. The BEAM raises it with no error_info.
//
// The reference of an open file leads to an object with:
//   * file - the OpenFile, whose reads need to come one after another
//   * isBusy - whether a call that waits is using the file
//
// Like on the BEAM, a call never overlaps another one on the same file: while the file is busy, every call
// gives einval, as it does on a closed file. The compiled functions let only the process that opened the file
// use it, which can't make another call while it waits, so an app doesn't get there.

const Erlang_Prim_File = {
  // Gives the bytes of a path with a null byte after them, which open_nif/2 takes.
  // Start internal_name2native/1
  "internal_name2native/1": (name) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError(
        "badarg",
        "prim_file",
        "internal_name2native",
        [name],
        null,
      );

    if (Type.isBinary(name)) {
      const bytes = Bitstring.toBytes(name);

      if (bytes.includes(0)) {
        raiseBadarg();
      }

      const result = new Uint8Array(bytes.length + 1);
      result.set(bytes);

      return Bitstring.fromBytes(result);
    }

    if (!Type.isList(name)) {
      raiseBadarg();
    }

    // The walk doesn't recurse, as a path can nest deeper than the JS stack allows.
    const pending = [name];
    const chars = [];

    while (pending.length > 0) {
      const item = pending.pop();

      if (Type.isProperList(item)) {
        const items = Type.listToArray(item);

        // The first item is taken first.
        for (let i = items.length - 1; i >= 0; --i) {
          pending.push(items[i]);
        }
      } else if (
        Type.isInteger(item) &&
        item !== 0 &&
        Bitstring.isUnicodeScalarValue(item)
      ) {
        chars.push(String.fromCodePoint(item));
      } else {
        raiseBadarg();
      }
    }

    return Bitstring.fromText(`${chars.join("")}\0`);
  },
  // End internal_name2native/1
  // Deps: []

  // Checks numbers that are positions or sizes. Gives null when they're right, or the reason the BEAM has
  // for them: badarg for a term that isn't a number, and einval for a number that isn't an integer from 0 to
  // 2^63 - 1.
  // Start _range_error/1
  "_range_error/1": (terms) => {
    if (!terms.every((term) => Type.isNumber(term))) {
      return "badarg";
    }

    const isInRange = (term) =>
      Type.isInteger(term) && term >= 0 && term < 2n ** 63n;

    return terms.every(isInRange) ? null : "einval";
  },
  // End _range_error/1
  // Deps: []

  // Runs a function of the module on the open file that the first argument is the reference of. Raises
  // badarg when it isn't one, in place of its caller, so that function has to call this one directly. Gives
  // einval when the file is closed or busy, which the BEAM checks before the other arguments. Otherwise calls
  // check, which gives null or the reason the other arguments are wrong for, and then operation with the
  // object of the reference.
  // Start _use_file/4
  "_use_file/4": (functionName, args, check, operation) => {
    const raiseBadarg = () =>
      Interpreter.raiseBifError(
        "badarg",
        "prim_file",
        functionName,
        args,
        null,
      );

    const [ref] = args;

    const handle = Type.isReference(ref)
      ? ERTS.nativeObjectRegistry.get(ref)
      : null;

    // The registry also holds other native objects.
    if (handle?.[Symbol.for("hologram.prim_file")] !== true) {
      raiseBadarg();
    }

    const reason = handle.isBusy || handle.file.isClosed ? "einval" : check();

    if (reason === "badarg") {
      raiseBadarg();
    }

    return reason === null
      ? operation(handle)
      : Type.tuple([Type.atom("error"), Type.atom(reason)]);
  },
  // End _use_file/4
  // Deps: []

  // Runs an operation of _use_file/4 that takes the OpenFile and gives a promise. The file is busy until the
  // promise settles.
  // Start _while_busy/2
  "_while_busy/2": async (handle, operation) => {
    handle.isBusy = true;

    try {
      return await operation(handle.file);
    } finally {
      handle.isBusy = false;
    }
  },
  // End _while_busy/2
  // Deps: []

  // Start advise_nif/4
  "advise_nif/4": (ref, offset, length, advice) => {
    const ADVICES = [
      "dont_need",
      "no_reuse",
      "normal",
      "random",
      "sequential",
      "will_need",
    ];

    return Erlang_Prim_File["_use_file/4"](
      "advise_nif",
      [ref, offset, length, advice],
      () => {
        const isValid =
          Type.isAtom(advice) && ADVICES.includes(Type.atomToString(advice));

        return (
          Erlang_Prim_File["_range_error/1"]([offset, length]) ??
          (isValid ? null : "einval")
        );
      },
      () => Type.atom("ok"),
    );
  },
  // End advise_nif/4
  // Deps: [:prim_file._range_error/1, :prim_file._use_file/4]

  // Gives what Linux does for a file that is open for reading, which checks the length first.
  // Start allocate_nif/3
  "allocate_nif/3": (ref, offset, length) =>
    Erlang_Prim_File["_use_file/4"](
      "allocate_nif",
      [ref, offset, length],
      () =>
        Erlang_Prim_File["_range_error/1"]([offset, length]) ??
        (length === 0 ? "einval" : "ebadf"),
    ),
  // End allocate_nif/3
  // Deps: [:prim_file._range_error/1, :prim_file._use_file/4]

  // Start close_nif/1
  "close_nif/1": (ref) =>
    Erlang_Prim_File["_use_file/4"](
      "close_nif",
      [ref],
      () => null,
      ({file}) => {
        file.close();

        return Type.atom("ok");
      },
    ),
  // End close_nif/1
  // Deps: [:prim_file._use_file/4]

  // Start open_nif/2
  "open_nif/2": (path, modes) => {
    if (!Type.isList(modes)) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_file",
        "open_nif",
        [path, modes],
        null,
      );
    }

    // The path ends with a null byte (see internal_name2native/1).
    const text = Type.isBinary(path) ? Bitstring.toJoinableText(path) : "";
    const end = text.indexOf("\0");

    const isValid = end !== -1 && !/[^\0]/.test(text.slice(end));

    if (!isValid || end === 0) {
      const reason = isValid ? "enoent" : "einval";

      return Promise.resolve(
        Type.tuple([Type.atom("error"), Type.atom(reason)]),
      );
    }

    // The BEAM ignores the tail of an improper list, and the items it doesn't know.
    const items = Type.listToArray(modes);

    const names = (Type.isImproperList(modes) ? items.slice(0, -1) : items)
      .filter((item) => Type.isAtom(item))
      .map((item) => Type.atomToString(item));

    if (["append", "exclusive", "write"].some((name) => names.includes(name))) {
      Interpreter.raiseNotYetPortedError(
        "prim_file",
        "open_nif",
        2,
        "files open for writing",
      );
    }

    return Erlang_Prim_File["_open_file/2"](text.slice(0, end), names);
  },
  // End open_nif/2
  // Deps: [:prim_file._open_file/2]

  // Opens the file at the path, a JS string, with the names of the modes.
  // Start _open_file/2
  "_open_file/2": async (path, modeNames) => {
    const open = (directory) => ERTS.fileSystem.openFile(path, {directory});

    let result = await open(modeNames.includes("directory"));
    let [status, value] = Type.tupleToArray(result);

    // With skip_type_check, the BEAM opens a directory without the directory mode too.
    if (
      modeNames.includes("skip_type_check") &&
      Type.atomToString(status) === "error" &&
      Type.atomToString(value) === "eisdir"
    ) {
      result = await open(true);
      [status, value] = Type.tupleToArray(result);
    }

    if (Type.atomToString(status) === "error") {
      return result;
    }

    const ref = ERTS.registerNativeObject({
      // See _use_file/4.
      [Symbol.for("hologram.prim_file")]: true,
      file: value,
      isBusy: false,
    });

    return Type.tuple([status, ref]);
  },
  // End _open_file/2
  // Deps: []

  // Start pread_nif/3
  "pread_nif/3": (ref, offset, size) =>
    Promise.resolve(
      Erlang_Prim_File["_use_file/4"](
        "pread_nif",
        [ref, offset, size],
        () => Erlang_Prim_File["_range_error/1"]([offset, size]),
        (handle) =>
          Erlang_Prim_File["_while_busy/2"](handle, (file) =>
            file.readAt(BigInt(offset), BigInt(size)),
          ),
      ),
    ),
  // End pread_nif/3
  // Deps: [:prim_file._range_error/1, :prim_file._use_file/4, :prim_file._while_busy/2]

  // Start pwrite_nif/3
  "pwrite_nif/3": (ref, offset, iovec) =>
    Erlang_Prim_File["_use_file/4"](
      "pwrite_nif",
      [ref, offset, iovec],
      () => {
        const writeError = Erlang_Prim_File["_write_error/1"](iovec);

        return writeError === "badarg"
          ? writeError
          : (Erlang_Prim_File["_range_error/1"]([offset]) ?? writeError);
      },
      () => Type.atom("ok"),
    ),
  // End pwrite_nif/3
  // Deps: [:prim_file._range_error/1, :prim_file._use_file/4, :prim_file._write_error/1]

  // Gives the file_info record alone, not in a tuple with ok.
  // Start read_handle_info_nif/1
  "read_handle_info_nif/1": (ref) =>
    Promise.resolve(
      Erlang_Prim_File["_use_file/4"](
        "read_handle_info_nif",
        [ref],
        () => null,
        (handle) =>
          Erlang_Prim_File["_while_busy/2"](handle, async (file) => {
            const result = await file.info();
            const [status, info] = Type.tupleToArray(result);

            return Type.atomToString(status) === "ok" ? info : result;
          }),
      ),
    ),
  // End read_handle_info_nif/1
  // Deps: [:prim_file._use_file/4, :prim_file._while_busy/2]

  // Start read_nif/2
  "read_nif/2": (ref, size) =>
    Promise.resolve(
      Erlang_Prim_File["_use_file/4"](
        "read_nif",
        [ref, size],
        () => Erlang_Prim_File["_range_error/1"]([size]),
        (handle) =>
          Erlang_Prim_File["_while_busy/2"](handle, (file) =>
            file.read(BigInt(size)),
          ),
      ),
    ),
  // End read_nif/2
  // Deps: [:prim_file._range_error/1, :prim_file._use_file/4, :prim_file._while_busy/2]

  // Start seek_nif/3
  "seek_nif/3": (ref, origin, offset) =>
    Promise.resolve(
      Erlang_Prim_File["_use_file/4"](
        "seek_nif",
        [ref, origin, offset],
        () => {
          const isValid =
            Type.isAtom(origin) &&
            ["bof", "cur", "eof"].includes(Type.atomToString(origin)) &&
            Type.isInteger(offset) &&
            BigInt.asIntN(64, BigInt(offset)) === BigInt(offset);

          return isValid ? null : "badarg";
        },
        (handle) =>
          Erlang_Prim_File["_while_busy/2"](handle, (file) =>
            file.seek(Type.atomToString(origin), BigInt(offset)),
          ),
      ),
    ),
  // End seek_nif/3
  // Deps: [:prim_file._use_file/4, :prim_file._while_busy/2]

  // Start sync_nif/2
  "sync_nif/2": (ref, isDataOnly) =>
    Erlang_Prim_File["_use_file/4"](
      "sync_nif",
      [ref, isDataOnly],
      // The BEAM reads it as a C int.
      () =>
        Type.isInteger(isDataOnly) &&
        Number(isDataOnly) === (Number(isDataOnly) | 0)
          ? null
          : "badarg",
      () => Type.atom("ok"),
    ),
  // End sync_nif/2
  // Deps: [:prim_file._use_file/4]

  // Start truncate_nif/1
  "truncate_nif/1": (ref) =>
    Erlang_Prim_File["_use_file/4"]("truncate_nif", [ref], () => "einval"),
  // End truncate_nif/1
  // Deps: [:prim_file._use_file/4]

  // Gives why a list of binaries can't be written to a file that is open for reading, or null when there is
  // nothing to write.
  // Start _write_error/1
  "_write_error/1": (iovec) => {
    if (!Type.isProperList(iovec)) {
      return "badarg";
    }

    const items = Type.listToArray(iovec);

    if (!items.every((item) => Type.isBinary(item))) {
      return "badarg";
    }

    return items.some((item) => Bitstring.byteCount(item) > 0) ? "ebadf" : null;
  },
  // End _write_error/1
  // Deps: []

  // Start write_nif/2
  "write_nif/2": (ref, iovec) =>
    Erlang_Prim_File["_use_file/4"](
      "write_nif",
      [ref, iovec],
      () => Erlang_Prim_File["_write_error/1"](iovec),
      () => Type.atom("ok"),
    ),
  // End write_nif/2
  // Deps: [:prim_file._use_file/4, :prim_file._write_error/1]
};

export default Erlang_Prim_File;
