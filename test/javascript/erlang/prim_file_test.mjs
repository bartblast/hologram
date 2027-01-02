"use strict";

import {File} from "node:buffer";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  deepTermFixture,
  defineRuntimeGlobals,
  droppedFile,
  installOpfs,
  raiseWithFrames,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import DroppedFileRegistry from "../../../assets/js/dropped_file_registry.mjs";
import Erlang_Prim_File from "../../../assets/js/erlang/prim_file.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/prim_file_test.exs
// Always update both together.

describe("Erlang_Prim_File", () => {
  const MODIFIED_AT = Date.UTC(2026, 6, 1, 12, 30, 15);

  const atom = Type.atom;
  const int = Type.integer;

  const eof = atom("eof");
  const ok = atom("ok");

  const error = (reason) => Type.tuple([atom("error"), atom(reason)]);
  const okWith = (value) => Type.tuple([ok, value]);
  const okBinary = (text) => okWith(Type.bitstring(text));

  const binaries = (...texts) =>
    Type.list(texts.map((text) => Type.bitstring(text)));

  const call = (functionName, ...args) =>
    Erlang_Prim_File[`${functionName}/${args.length}`](...args);

  // Calls the function, which can give a promise, and compares the term.
  const assertGives = async (expected, functionName, ...args) =>
    assertBoxedStrictEqual(await call(functionName, ...args), expected);

  // Calls the function once, and fails unless it raises badarg before it gives a promise, with the function's
  // own name and args in the top frame, and no error_info.
  const assertBadarg = (functionName, ...args) => {
    let error = null;

    try {
      call(functionName, ...args);
    } catch (caught) {
      error = caught;
    }

    assert.isNotNull(error);

    assertBoxedError(
      () => {
        throw error;
      },
      "ArgumentError",
      "argument error",
    );

    const [frame] = error.stacktrace;

    assert.strictEqual(frame.module, "prim_file");
    assert.strictEqual(frame.function, functionName);
    assert.deepStrictEqual(frame.arityOrArgs, Type.list(args));
    assert.isNull(frame.errorInfo);
  };

  const assertWrongRefs = (functionName, ...otherArgs) => {
    const wrongRefs = [atom("abc"), ERTS.registerNativeObject({})];

    for (const ref of wrongRefs) {
      assertBadarg(functionName, ref, ...otherArgs);
    }
  };

  const assertClosed = async (functionName, ...otherArgs) => {
    call("close_nif", file);
    await assertGives(error("einval"), functionName, file, ...otherArgs);
  };

  const open = (path, ...modeNames) =>
    call(
      "open_nif",
      call("internal_name2native", Type.bitstring(path)),
      Type.list(modeNames.map((name) => atom(name))),
    );

  const openFile = async (...args) => {
    const [status, ref] = Type.tupleToArray(await open(...args));
    assert.deepStrictEqual(status, ok);

    return ref;
  };

  let file, originalStorage;

  beforeEach(async () => {
    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");

    installOpfs().files.set(
      "hologram_files",
      new Map([
        ["a.txt", new File(["abcdef"], "a.txt", {lastModified: MODIFIED_AT})],
        ["dir", new Map()],
      ]),
    );

    file = await openFile("a.txt", "read");
  });

  afterEach(() => {
    if (originalStorage) {
      Object.defineProperty(navigator, "storage", originalStorage);
    } else {
      delete navigator.storage;
    }
  });

  describe("advise_nif/4", () => {
    it("gives ok", async () => {
      for (const advice of [
        "dont_need",
        "no_reuse",
        "normal",
        "random",
        "sequential",
        "will_need",
      ]) {
        await assertGives(ok, "advise_nif", file, int(0), int(1), atom(advice));
      }
    });

    it("unknown advice", async () => {
      for (const advice of [atom("abc"), Type.bitstring("normal")]) {
        await assertGives(
          error("einval"),
          "advise_nif",
          file,
          int(0),
          int(1),
          advice,
        );
      }
    });

    it("numbers out of range", async () => {
      for (const [offset, length] of [
        [int(-1), int(1)],
        [Type.float(1.0), int(1)],
        [int(0), int(-1)],
        [int(0), int(2n ** 64n)],
      ]) {
        await assertGives(
          error("einval"),
          "advise_nif",
          file,
          offset,
          length,
          atom("normal"),
        );
      }
    });

    it("args that aren't numbers", () => {
      assertBadarg("advise_nif", file, atom("a"), int(1), atom("abc"));
      assertBadarg("advise_nif", file, int(-1), atom("a"), atom("normal"));
    });

    it("closed file", () =>
      assertClosed("advise_nif", atom("a"), int(1), int(1)));

    it("wrong reference", () =>
      assertWrongRefs("advise_nif", int(0), int(1), atom("normal")));
  });

  describe("allocate_nif/3", () => {
    // Client-only: the BEAM gives it on Linux, and ok on macOS.
    it("gives ebadf", () =>
      assertGives(error("ebadf"), "allocate_nif", file, int(0), int(1)));

    // Client-only: the BEAM gives it on Linux, and ok on macOS.
    it("no bytes", () =>
      assertGives(error("einval"), "allocate_nif", file, int(0), int(0)));

    it("numbers out of range", async () => {
      for (const [offset, length] of [
        [int(-1), int(1)],
        [Type.float(1.0), int(1)],
        [int(0), int(2n ** 64n)],
      ]) {
        await assertGives(
          error("einval"),
          "allocate_nif",
          file,
          offset,
          length,
        );
      }
    });

    it("args that aren't numbers", () => {
      assertBadarg("allocate_nif", file, atom("a"), int(1));
      assertBadarg("allocate_nif", file, int(-1), atom("a"));
    });

    it("closed file", () => assertClosed("allocate_nif", atom("a"), int(1)));

    it("wrong reference", () =>
      assertWrongRefs("allocate_nif", int(0), int(1)));
  });

  // Client-only: the BEAM lets only the process that opened the file use it, which can't make another call
  // while it waits.
  describe("calls that overlap", () => {
    it("give einval until the first one ends", async () => {
      const first = call("read_nif", file, int(2));

      // All are made before the first one can end.
      const others = [
        call("advise_nif", file, int(0), int(1), atom("normal")),
        call("allocate_nif", file, int(0), int(1)),
        call("close_nif", file),
        call("pread_nif", file, int(0), int(1)),
        call("pwrite_nif", file, int(0), binaries("")),
        call("read_handle_info_nif", file),
        call("read_nif", file, int(1)),
        call("seek_nif", file, atom("bof"), int(0)),
        call("sync_nif", file, int(0)),
        call("truncate_nif", file),
        call("write_nif", file, binaries("")),
      ];

      for (const result of await Promise.all(others)) {
        assertBoxedStrictEqual(result, error("einval"));
      }

      assertBoxedStrictEqual(await first, okBinary("ab"));
      await assertGives(okBinary("cd"), "read_nif", file, int(2));
      await assertGives(ok, "close_nif", file);
    });

    it("the file can be used after a call that failed", async () => {
      const handle = ERTS.nativeObjectRegistry.get(file);
      const openedFile = handle.file;

      handle.file = {
        isClosed: false,
        read: () => Promise.reject(new Error("my_error")),
      };

      let message = null;

      try {
        await call("read_nif", file, int(1));
      } catch (error) {
        message = error.message;
      }

      assert.strictEqual(message, "my_error");

      handle.file = openedFile;
      await assertGives(okBinary("a"), "read_nif", file, int(1));
    });
  });

  describe("close_nif/1", () => {
    it("closes the file", async () => {
      await assertGives(ok, "close_nif", file);
      await assertGives(error("einval"), "read_nif", file, int(1));
    });

    it("closed file", () => assertClosed("close_nif"));
    it("wrong reference", () => assertWrongRefs("close_nif"));
  });

  // Client-only: only a page has dropped files.
  describe("dropped files", () => {
    afterEach(() => {
      DroppedFileRegistry.entries = new Map();
    });

    it("are read in parts", async () => {
      DroppedFileRegistry.put(
        "id_1",
        droppedFile(new File(["abcdef"], "notes.txt")),
      );

      const dropped = await openFile("/$hologram/drops/id_1/notes.txt");

      await assertGives(okBinary("abcd"), "read_nif", dropped, int(4));
      await assertGives(okBinary("bc"), "pread_nif", dropped, int(1), int(2));
      await assertGives(okBinary("ef"), "read_nif", dropped, int(4));
      await assertGives(eof, "read_nif", dropped, int(4));
      await assertGives(ok, "close_nif", dropped);
    });
  });

  describe("internal_name2native/1", () => {
    const assertNative = (name, bytes) =>
      assertBoxedStrictEqual(
        call("internal_name2native", name),
        Bitstring.fromBytes(bytes),
      );

    it("binary", () => {
      assertNative(Type.bitstring("ab"), [97, 98, 0]);
      assertNative(Type.bitstring("ż"), [197, 188, 0]);
      assertNative(Type.bitstring(""), [0]);
    });

    it("binary that isn't valid UTF-8", () =>
      assertNative(Bitstring.fromBytes([97, 255]), [97, 255, 0]));

    it("list", () => {
      assertNative(Type.list([]), [0]);
      assertNative(Type.charlist("ab"), [97, 98, 0]);

      assertNative(
        Type.list([int(0x17c), int(0x1f600)]),
        [197, 188, 240, 159, 152, 128, 0],
      );
    });

    it("nested list", () =>
      assertNative(
        Type.list([
          int(97),
          Type.list([int(98), Type.list([]), Type.list([int(99)])]),
          int(100),
        ]),
        [97, 98, 99, 100, 0],
      ));

    it("deeply nested list", () =>
      assertNative(deepTermFixture("list", {leaf: Type.list()}), [0]));

    it("null characters", () => {
      for (const name of [
        Type.bitstring("a\0"),
        Type.bitstring("a\0b"),
        Type.list([int(0)]),
        Type.list([int(97), int(0)]),
      ]) {
        assertBadarg("internal_name2native", name);
      }
    });

    it("invalid characters", () => {
      for (const char of [
        int(-1),
        int(0xd800),
        int(0x110000),
        int(2n ** 70n),
        Type.float(1.5),
        atom("a"),
        Type.bitstring("a"),
      ]) {
        assertBadarg("internal_name2native", Type.list([int(97), char]));
      }
    });

    it("improper list", () =>
      assertBadarg(
        "internal_name2native",
        Type.improperList([int(97), int(98)]),
      ));

    it("other terms", () => {
      for (const name of [atom("ab"), int(1), Type.bitstring([1, 0, 1])]) {
        assertBadarg("internal_name2native", name);
      }
    });
  });

  describe("open_nif/2", () => {
    const path = Bitstring.fromBytes([97, 46, 116, 120, 116, 0]);

    it("opens a file", async () => {
      const opened = await openFile("a.txt", "read");

      assert.isTrue(Type.isReference(opened));
      await assertGives(okBinary("abcdef"), "read_nif", opened, int(9));
    });

    it("each opened file has its own position", async () => {
      const other = await openFile("a.txt", "read");

      await assertGives(okBinary("ab"), "read_nif", file, int(2));
      await assertGives(okBinary("a"), "read_nif", other, int(1));
      await assertGives(ok, "close_nif", other);
      await assertGives(okBinary("c"), "read_nif", file, int(1));
    });

    it("modes that change nothing", async () => {
      await openFile("a.txt");
      await openFile("a.txt", "abc", "raw", "sync", "skip_type_check");

      const result = await call("open_nif", path, Type.list([int(1)]));
      assert.deepStrictEqual(Type.tupleGet(result, 0), ok);
    });

    // Client-only: on the BEAM the compiled function fails on such a list after it calls this one.
    it("the tail of an improper list of modes is ignored", async () => {
      const result = await call(
        "open_nif",
        path,
        Type.improperList([atom("read"), atom("write")]),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), ok);
    });

    it("directory", async () => {
      assertBoxedStrictEqual(await open("dir", "read"), error("eisdir"));

      for (const mode of ["directory", "skip_type_check"]) {
        const directory = await openFile("dir", "read", mode);

        await assertGives(error("eisdir"), "read_nif", directory, int(1));
      }
    });

    it("file in directory mode", async () => {
      assertBoxedStrictEqual(
        await open("a.txt", "directory"),
        error("enotdir"),
      );

      assertBoxedStrictEqual(
        await open("a.txt", "directory", "skip_type_check"),
        error("enotdir"),
      );
    });

    it("missing path", async () => {
      assertBoxedStrictEqual(await open("missing.txt"), error("enoent"));
      assertBoxedStrictEqual(await open(""), error("enoent"));

      assertBoxedStrictEqual(
        await open("missing.txt", "skip_type_check"),
        error("enoent"),
      );
    });

    it("path that isn't valid UTF-8", () =>
      assertGives(
        error("enoent"),
        "open_nif",
        call("internal_name2native", Bitstring.fromBytes([97, 255])),
        Type.list([]),
      ));

    // Client-only: the BEAM's compiled function always gives a path that ends with a null byte.
    it("path that isn't a binary with a null byte only at its end", async () => {
      for (const wrongPath of [
        atom("a"),
        Type.charlist("a.txt\0"),
        Type.bitstring(""),
        Type.bitstring("a.txt"),
        Type.bitstring("a.txt\0b\0"),
      ]) {
        // The path is checked before the modes.
        await assertGives(
          error("einval"),
          "open_nif",
          wrongPath,
          Type.list([atom("write")]),
        );
      }

      const result = await call(
        "open_nif",
        Type.bitstring("a.txt\0\0"),
        Type.list([]),
      );

      assert.deepStrictEqual(Type.tupleGet(result, 0), ok);
    });

    it("modes that aren't a list", () =>
      assertBadarg("open_nif", path, atom("read")));

    // Client-only: the BEAM can write open files.
    it("modes for writing", () => {
      for (const mode of ["append", "exclusive", "write"]) {
        let error = null;

        try {
          call("open_nif", path, Type.list([atom("read"), atom(mode)]));
        } catch (caught) {
          error = caught;
        }

        assert.instanceOf(error, HologramInterpreterError);

        assert.include(
          error.message,
          "Function :prim_file.open_nif/2 is not yet ported for files open for writing.",
        );
      }
    });
  });

  describe("pread_nif/3", () => {
    it("reads from the offset and leaves the position", async () => {
      await assertGives(okBinary("bc"), "pread_nif", file, int(1), int(2));
      await assertGives(okBinary("f"), "pread_nif", file, int(5), int(9));
      await assertGives(okBinary("a"), "read_nif", file, int(1));
    });

    it("nothing to read", async () => {
      await assertGives(eof, "pread_nif", file, int(0), int(0));
      await assertGives(eof, "pread_nif", file, int(6), int(1));
      await assertGives(eof, "pread_nif", file, int(2 ** 40), int(1));
    });

    it("numbers out of range", async () => {
      for (const [offset, size] of [
        [int(-1), int(1)],
        [Type.float(1.0), int(1)],
        [int(2n ** 63n), int(1)],
        [int(0), int(-1)],
        [int(0), Type.float(1.0)],
      ]) {
        await assertGives(error("einval"), "pread_nif", file, offset, size);
      }
    });

    it("args that aren't numbers", () => {
      assertBadarg("pread_nif", file, atom("a"), int(1));
      assertBadarg("pread_nif", file, int(-1), atom("a"));
    });

    it("closed file", () => assertClosed("pread_nif", atom("a"), int(1)));
    it("wrong reference", () => assertWrongRefs("pread_nif", int(0), int(1)));
  });

  describe("pwrite_nif/3", () => {
    it("gives ebadf", () =>
      assertGives(
        error("ebadf"),
        "pwrite_nif",
        file,
        int(0),
        binaries("", "a"),
      ));

    it("nothing to write", async () => {
      await assertGives(ok, "pwrite_nif", file, int(0), binaries());
      await assertGives(ok, "pwrite_nif", file, int(0), binaries(""));
    });

    it("offset out of range", async () => {
      for (const offset of [int(-1), Type.float(1.5), int(2n ** 64n)]) {
        await assertGives(
          error("einval"),
          "pwrite_nif",
          file,
          offset,
          binaries("a"),
        );

        await assertGives(
          error("einval"),
          "pwrite_nif",
          file,
          offset,
          binaries(""),
        );
      }
    });

    it("offset that isn't a number", () =>
      assertBadarg("pwrite_nif", file, atom("a"), binaries("a")));

    it("data that isn't a list of binaries", () =>
      assertBadarg("pwrite_nif", file, int(-1), Type.list([atom("a")])));

    it("closed file", () =>
      assertClosed("pwrite_nif", atom("a"), binaries("a")));

    it("wrong reference", () =>
      assertWrongRefs("pwrite_nif", int(0), binaries("a")));
  });

  describe("read_handle_info_nif/1", () => {
    it("file", async () => {
      const info = Type.tupleToArray(await call("read_handle_info_nif", file));

      assert.strictEqual(info.length, 14);

      assert.deepStrictEqual(info.slice(0, 3), [
        atom("file_info"),
        int(6),
        atom("regular"),
      ]);

      // The seconds since 1970.
      assert.deepStrictEqual(info[5], int(MODIFIED_AT / 1_000));
    });

    it("directory", async () => {
      const directory = await openFile("dir", "directory");
      const info = await call("read_handle_info_nif", directory);

      assert.deepStrictEqual(Type.tupleGet(info, 2), atom("directory"));
    });

    // Client-only: on the BEAM an open file stays readable after it's deleted.
    it("deleted file", async () => {
      await ERTS.fileSystem.deleteFile("a.txt");

      await assertGives(error("enoent"), "read_handle_info_nif", file);
    });

    it("closed file", () => assertClosed("read_handle_info_nif"));
    it("wrong reference", () => assertWrongRefs("read_handle_info_nif"));
  });

  describe("read_nif/2", () => {
    it("reads the parts one after another", async () => {
      await assertGives(okBinary("abcd"), "read_nif", file, int(4));
      await assertGives(okBinary("ef"), "read_nif", file, int(4));
      await assertGives(eof, "read_nif", file, int(4));
    });

    // Client-only: the BEAM's compiled function gives an empty binary without calling this one.
    it("no bytes", () => assertGives(eof, "read_nif", file, int(0)));

    // Client-only: the BEAM gives enomem, as it makes room for all the bytes first.
    it("huge size", () =>
      assertGives(okBinary("abcdef"), "read_nif", file, int(2n ** 62n)));

    it("size out of range", async () => {
      for (const size of [Type.float(1.5), int(2n ** 64n)]) {
        await assertGives(error("einval"), "read_nif", file, size);
      }
    });

    // Client-only: the BEAM's compiled function gives badarg without calling this one.
    it("negative size", () =>
      assertGives(error("einval"), "read_nif", file, int(-1)));

    // Client-only: the BEAM's compiled function fails before it calls this one.
    it("size that isn't a number", () =>
      assertBadarg("read_nif", file, atom("a")));

    it("closed file", () => assertClosed("read_nif", int(1)));
    it("wrong reference", () => assertWrongRefs("read_nif", int(1)));
  });

  describe("seek_nif/3", () => {
    const seek = (origin, offset) =>
      call("seek_nif", file, atom(origin), int(offset));

    it("moves the position", async () => {
      assertBoxedStrictEqual(await seek("bof", 2), okWith(int(2)));
      await assertGives(okBinary("c"), "read_nif", file, int(1));

      assertBoxedStrictEqual(await seek("cur", 1), okWith(int(4)));
      await assertGives(okBinary("e"), "read_nif", file, int(1));

      assertBoxedStrictEqual(await seek("eof", -1), okWith(int(5)));
      await assertGives(okBinary("f"), "read_nif", file, int(1));
    });

    it("moves past the end", async () => {
      assertBoxedStrictEqual(await seek("bof", 2 ** 40), okWith(int(2 ** 40)));
      await assertGives(eof, "read_nif", file, int(1));
    });

    // Client-only: the file systems of Linux have lower limits.
    it("the last position", async () => {
      const position = 2n ** 63n - 1n;

      assertBoxedStrictEqual(
        await seek("bof", position),
        okWith(int(position)),
      );

      await assertGives(eof, "read_nif", file, int(1));
      await assertGives(eof, "pread_nif", file, int(position), int(1));
    });

    it("position before the start", async () => {
      assertBoxedStrictEqual(await seek("bof", -1), error("einval"));
      assertBoxedStrictEqual(await seek("bof", -(2n ** 63n)), error("einval"));
      assertBoxedStrictEqual(await seek("eof", -7), error("einval"));
    });

    it("wrong args", () => {
      for (const [origin, offset] of [
        [atom("bof"), Type.float(1.0)],
        [atom("bof"), int(2n ** 63n)],
        [atom("bof"), int(-(2n ** 63n) - 1n)],
        [atom("bof"), atom("a")],
        [atom("abc"), int(1)],
      ]) {
        assertBadarg("seek_nif", file, origin, offset);
      }
    });

    it("closed file", () => assertClosed("seek_nif", atom("bof"), atom("a")));

    it("wrong reference", () =>
      assertWrongRefs("seek_nif", atom("bof"), int(0)));
  });

  // Client-only: on the BEAM the compiled functions that call these ones turn the error into a term.
  describe("stacktrace of badarg", () => {
    let originalPorts;

    // Gives the ports frames, as a build does. There the ports that wait get theirs from the scheduler, and
    // have to raise in the same way.
    beforeEach(() => {
      originalPorts = {...Erlang_Prim_File};

      for (const [key, port] of Object.entries(originalPorts)) {
        const [functionName, arity] = key.split("/");

        Erlang_Prim_File[key] = Interpreter.defineErlangFunction(
          "prim_file",
          functionName,
          Number(arity),
          port,
          false,
        );
      }
    });

    afterEach(() => {
      Object.assign(Erlang_Prim_File, originalPorts);
    });

    for (const [functionName, argCount] of [
      ["advise_nif", 4],
      ["allocate_nif", 3],
      ["close_nif", 1],
      ["internal_name2native", 1],
      ["open_nif", 2],
      ["pread_nif", 3],
      ["pwrite_nif", 3],
      ["read_handle_info_nif", 1],
      ["read_nif", 2],
      ["seek_nif", 3],
      ["sync_nif", 2],
      ["truncate_nif", 1],
      ["write_nif", 2],
    ]) {
      it(`${functionName}/${argCount}`, () => {
        const args = Array(argCount).fill(atom("abc"));
        const {stacktrace} = raiseWithFrames(() => call(functionName, ...args));

        assert.deepStrictEqual(
          stacktrace.map((frame) => [frame.function, frame.arityOrArgs]),
          [[functionName, Type.list(args)]],
        );
      });
    }
  });

  describe("sync_nif/2", () => {
    it("gives ok", async () => {
      await assertGives(ok, "sync_nif", file, int(0));
      await assertGives(ok, "sync_nif", file, int(1));
    });

    // Client-only: the BEAM's compiled functions give only 0 and 1.
    it("number that isn't a 32-bit integer", async () => {
      await assertGives(ok, "sync_nif", file, int(2n ** 31n - 1n));

      for (const isDataOnly of [
        atom("true"),
        Type.float(1.0),
        int(2n ** 31n),
        int(2n ** 64n),
      ]) {
        assertBadarg("sync_nif", file, isDataOnly);
      }
    });

    it("closed file", () => assertClosed("sync_nif", int(0)));
    it("wrong reference", () => assertWrongRefs("sync_nif", int(0)));
  });

  describe("truncate_nif/1", () => {
    it("gives einval", () =>
      assertGives(error("einval"), "truncate_nif", file));

    it("closed file", () => assertClosed("truncate_nif"));
    it("wrong reference", () => assertWrongRefs("truncate_nif"));
  });

  describe("write_nif/2", () => {
    it("gives ebadf", () =>
      assertGives(error("ebadf"), "write_nif", file, binaries("", "a")));

    it("nothing to write", async () => {
      await assertGives(ok, "write_nif", file, binaries());
      await assertGives(ok, "write_nif", file, binaries("", ""));
    });

    // Client-only: the BEAM's compiled function fails before it calls this one.
    it("data that isn't a list of binaries", () => {
      for (const iovec of [
        Type.bitstring("a"),
        Type.list([Type.bitstring("a"), int(97)]),
        Type.list([Type.bitstring([1, 0, 1])]),
        Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
      ]) {
        assertBadarg("write_nif", file, iovec);
      }
    });

    it("closed file", () => assertClosed("write_nif", binaries("a")));
    it("wrong reference", () => assertWrongRefs("write_nif", binaries("a")));
  });
});
