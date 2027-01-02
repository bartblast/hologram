"use strict";

import {File} from "node:buffer";
import {gunzipSync} from "node:zlib";

// Imported by path and installed by hand, for the reasons durability_test.mjs gives.
import FDBFactory from "../../assets/node_modules/fake-indexeddb/build/esm/FDBFactory.js";
import FDBKeyRange from "../../assets/node_modules/fake-indexeddb/build/esm/FDBKeyRange.js";
import FDBObjectStore from "../../assets/node_modules/fake-indexeddb/build/esm/FDBObjectStore.js";

import {
  assert,
  callFromAnotherTab,
  defineRuntimeGlobals,
  droppedFile,
  droppedFolder,
  installOpfs,
  sinon,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import DroppedFileRegistry from "../../assets/js/dropped_file_registry.mjs";
import ERTS from "../../assets/js/erts.mjs";
import FileInfoStore from "../../assets/js/file_info_store.mjs";
import FileLocks from "../../assets/js/file_locks.mjs";
import FileSystem from "../../assets/js/file_system.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("FileSystem", () => {
  const DROPS = "/$hologram/drops";
  const FILES = "/$hologram/files";

  let opfs, originalIndexedDB, originalKeyRange, originalLocks, originalStorage;

  const error = (reason) => Type.tuple([Type.atom("error"), Type.atom(reason)]);
  const ok = (value) => Type.tuple([Type.atom("ok"), value]);

  const charlists = (names) =>
    Type.list(names.map((name) => Type.charlist(name)));

  const setGlobal = (name, value) =>
    Object.defineProperty(globalThis, name, {configurable: true, value});

  const restoreGlobal = (name, original) => {
    if (original) {
      Object.defineProperty(globalThis, name, original);
    } else {
      delete globalThis[name];
    }
  };

  const setStorage = (storage) =>
    Object.defineProperty(navigator, "storage", {
      configurable: true,
      value: storage,
    });

  // Gives the names and the contents of the app's files, with an object for each directory.
  const tree = async (entries = opfs.files.get("hologram_files")) => {
    const contents = {};

    for (const [name, entry] of entries) {
      contents[name] =
        entry instanceof Map
          ? await tree(entry)
          : new TextDecoder().decode(await new File([entry], "").arrayBuffer());
    }

    return contents;
  };

  const TREE = {"a.txt": "a", dir: {"b.txt": "bb", sub: {"c.txt": "ccc"}}};

  const setLocks = (locks) =>
    Object.defineProperty(navigator, "locks", {
      configurable: true,
      value: locks,
    });

  const ENTRY_1 = {
    changedAt: Date.UTC(2026, 0, 2, 3, 4, 6, 999),
    modifiedAt: Date.UTC(2026, 0, 2, 3, 4, 5, 999),
  };

  const ENTRY_2 = {
    changedAt: Date.UTC(2026, 5, 6, 7, 8, 10),
    modifiedAt: Date.UTC(2026, 5, 6, 7, 8, 9),
  };

  const putEntry = async (names, entry) => {
    const store = await FileInfoStore.open();
    await store.update(names, () => entry);
  };

  const clearEntry = async (names) => {
    const store = await FileInfoStore.open();
    await store.clear(names);
  };

  const getEntry = async (names) => {
    const store = await FileInfoStore.open();

    return store.get(names);
  };

  const deleteDatabase = () =>
    new Promise((resolve, reject) => {
      const request = indexedDB.deleteDatabase("hologram_file_info");
      request.onerror = () => reject(request.error);
      request.onsuccess = resolve;
    });

  // What a browser can lack, with the functions that take it away.
  const missingFeatures = [
    ["OPFS", () => setStorage({})],
    ["storage", () => setStorage(undefined)],
    ["locks", () => setLocks(undefined)],
    [
      // A page without a secure context has neither
      "storage and locks",
      () => {
        setStorage(undefined);
        setLocks(undefined);
      },
    ],
  ];

  const putDrops = () => {
    DroppedFileRegistry.put(
      "id_1",
      droppedFile(new File(["note"], "notes.txt")),
    );

    DroppedFileRegistry.put(
      "id_2",
      droppedFolder("photos", [new File(["a"], "a.png")]),
    );
  };

  // Puts the page away for the Back button, and shows it again a bit later.
  const leaveAndReturn = () => {
    const dispatch = (type) =>
      window.dispatchEvent(
        Object.assign(new window.Event(type), {persisted: true}),
      );

    dispatch("pagehide");
    setImmediate(() => setImmediate(() => dispatch("pageshow")));
  };

  // Makes the files of OPFS the ones that the function gives for a handle of the stand-in.
  const wrapFiles = (wrap) => {
    const wrapDirectory = (directory) => ({
      ...directory,
      getDirectoryHandle: async (...args) =>
        wrapDirectory(await directory.getDirectoryHandle(...args)),
      getFileHandle: async (...args) =>
        wrap(await directory.getFileHandle(...args)),
    });

    const {storage} = navigator;

    setStorage({
      getDirectory: async () => wrapDirectory(await storage.getDirectory()),
    });
  };

  before(() => {
    originalIndexedDB = Object.getOwnPropertyDescriptor(
      globalThis,
      "indexedDB",
    );

    originalKeyRange = Object.getOwnPropertyDescriptor(
      globalThis,
      "IDBKeyRange",
    );
  });

  after(() => {
    restoreGlobal("indexedDB", originalIndexedDB);
    restoreGlobal("IDBKeyRange", originalKeyRange);
  });

  beforeEach(() => {
    // Each test has databases of its own.
    setGlobal("indexedDB", new FDBFactory());
    setGlobal("IDBKeyRange", FDBKeyRange);

    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");
    FileLocks.pending = new Set();
    opfs = installOpfs();
    originalLocks = Object.getOwnPropertyDescriptor(navigator, "locks");

    opfs.files.set(
      "hologram_files",
      new Map([
        ["a.txt", "a"],
        [
          "dir",
          new Map([
            ["b.txt", "bb"],
            ["sub", new Map([["c.txt", "ccc"]])],
          ]),
        ],
      ]),
    );
  });

  afterEach(async () => {
    sinon.restore();
    await FileInfoStore.reset();

    DroppedFileRegistry.entries = new Map();
    ERTS.workingDirectory = FILES;
    ERTS.workingDirectoryChangeHook = null;

    if (originalStorage) {
      Object.defineProperty(navigator, "storage", originalStorage);
    } else {
      delete navigator.storage;
    }

    if (originalLocks) {
      Object.defineProperty(navigator, "locks", originalLocks);
    } else {
      delete navigator.locks;
    }
  });

  describe("paths", () => {
    const readable = [
      [`${FILES}/a.txt`, "a"],
      ["//$hologram//files///dir///b.txt", "bb"],
      ["/./$hologram/./files/./dir/./b.txt", "bb"],
      [`${FILES}/dir/../a.txt`, "a"],
      [`${FILES}/dir/sub/../../a.txt`, "a"],
      [`${FILES}/../files/a.txt`, "a"],
      ["/$hologram/../../$hologram/files/a.txt", "a"],
      ["/../../$hologram/files/a.txt", "a"],
      ["a.txt", "a"],
      ["./dir/b.txt", "bb"],
      ["dir/sub/../../a.txt", "a"],
      ["../files/a.txt", "a"],
      ["../../../$hologram/files/a.txt", "a"],
    ];

    for (const [path, content] of readable) {
      it(`${path} leads to a file`, async () => {
        const result = await FileSystem.readFile(path);

        assert.deepStrictEqual(
          result,
          ok(Bitstring.fromBytes(new TextEncoder().encode(content))),
        );
      });
    }

    const failing = [
      // A file used as a directory
      ["a.txt/", "enotdir"],
      ["a.txt/.", "enotdir"],
      ["a.txt/..", "enotdir"],
      ["a.txt/b.txt", "enotdir"],
      ["a.txt/../a.txt", "enotdir"],
      ["dir/b.txt/", "enotdir"],
      [`${FILES}/a.txt/`, "enotdir"],
      // A directory used as a file
      ["/", "eisdir"],
      ["/..", "eisdir"],
      [FILES, "eisdir"],
      [`${FILES}/`, "eisdir"],
      [`${FILES}/dir`, "eisdir"],
      [".", "eisdir"],
      ["..", "eisdir"],
      ["dir", "eisdir"],
      ["dir/", "eisdir"],
      ["dir/sub/..", "eisdir"],
      // Nothing there
      [`${FILES}/nonexistent`, "enoent"],
      ["nonexistent", "enoent"],
      ["nonexistent/", "enoent"],
      ["nonexistent/../a.txt", "enoent"],
      ["dir/nonexistent/c.txt", "enoent"],
      // Outside the app's files
      ["/a.txt", "enoent"],
      ["/dir/b.txt", "enoent"],
      ["/files/a.txt", "enoent"],
      ["../a.txt", "enoent"],
      ["../../a.txt", "enoent"],
      // The byte 255, which isn't valid UTF-8
      ["/\u{DCFF}", "enoent"],
      ["\u{DCFF}", "enoent"],
    ];

    for (const [path, reason] of failing) {
      it(`${JSON.stringify(path)} gives ${reason}`, async () => {
        const result = await FileSystem.readFile(path);

        assert.deepStrictEqual(result, error(reason));
      });
    }

    describe("with a name that is too long", () => {
      const LONGEST = `${"ż".repeat(127)}a`;
      const TOO_LONG = "ż".repeat(128);

      it("the longest name that isn't", async () => {
        opfs.files.get("hologram_files").set(LONGEST, "a");

        assert.deepStrictEqual(
          await FileSystem.readFile(LONGEST),
          ok(Bitstring.fromBytes([97])),
        );

        assert.deepStrictEqual(
          await FileSystem.readFile(`dir/${LONGEST}`),
          error("enoent"),
        );
      });

      for (const [label, path, reason] of [
        ["last", TOO_LONG, "enametoolong"],
        ["with a slash", `${TOO_LONG}/`, "enametoolong"],
        ["before the last", `dir/${TOO_LONG}/a.txt`, "enametoolong"],
        ["before ..", `${TOO_LONG}/../a.txt`, "enametoolong"],
        ["in the root directory", `/${TOO_LONG}`, "enametoolong"],
        ["in the drops", `${DROPS}/${TOO_LONG}`, "enametoolong"],
        ["in a missing directory", `nonexistent/${TOO_LONG}`, "enoent"],
        ["in a file", `a.txt/${TOO_LONG}`, "enotdir"],
        // The stand-in refuses a backslash, as Chrome does.
        ["with a backslash", `\\${"a".repeat(255)}`, "enametoolong"],
        // An invalid byte counts as one.
        ["256 invalid bytes", "\u{DCFF}".repeat(256), "enametoolong"],
        ["255 invalid bytes", "\u{DCFF}".repeat(255), "enoent"],
      ]) {
        it(label, async () => {
          assert.deepStrictEqual(
            await FileSystem.readFile(path),
            error(reason),
          );

          assert.deepStrictEqual(await FileSystem.info(path), error(reason));

          assert.deepStrictEqual(
            await FileSystem.listDirectory(path),
            error(reason),
          );

          assert.deepStrictEqual(
            await FileSystem.setWorkingDirectory(path),
            error(reason),
          );
        });
      }

      it("dropped entries can be read", async () => {
        DroppedFileRegistry.put(
          "id_1",
          droppedFolder(TOO_LONG, [new File(["a"], TOO_LONG)]),
        );

        const path = `${DROPS}/id_1/${TOO_LONG}`;

        assert.deepStrictEqual(
          await FileSystem.readFile(`${path}/${TOO_LONG}`),
          ok(Bitstring.fromBytes([97])),
        );

        assert.deepStrictEqual(
          await FileSystem.readFile(`${path}/${TOO_LONG}a`),
          error("enametoolong"),
        );
      });
    });

    it("start at the working directory when they aren't absolute", async () => {
      ERTS.workingDirectory = `${FILES}/dir/sub`;

      assert.deepStrictEqual(
        await FileSystem.readFile("c.txt"),
        ok(Bitstring.fromBytes([99, 99, 99])),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("../b.txt"),
        ok(Bitstring.fromBytes([98, 98])),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile(`${FILES}/a.txt`),
        ok(Bitstring.fromBytes([97])),
      );
    });

    it("use the working directory of the time of the call", async () => {
      ERTS.workingDirectory = `${FILES}/dir`;
      const promise = FileSystem.readFile("b.txt");
      ERTS.workingDirectory = "/";

      assert.deepStrictEqual(await promise, ok(Bitstring.fromBytes([98, 98])));
    });

    it("don't lead to what is beside the app's files in OPFS", async () => {
      opfs.files.set("hologram_page_snapshot_1", "snapshot");

      for (const directory of ["/", "/$hologram/", "../", ""]) {
        assert.deepStrictEqual(
          await FileSystem.readFile(`${directory}hologram_page_snapshot_1`),
          error("enoent"),
        );
      }
    });
  });

  describe("an entry that changes its kind while it's looked up", () => {
    // Calls the function after each lookup in the directory of the app's files that found the other kind,
    // with the number of such lookups.
    const afterMismatch = (change) => {
      const {storage} = navigator;
      let count = 0;

      setStorage({
        getDirectory: async () => {
          const root = await storage.getDirectory();
          const files = await root.getDirectoryHandle("hologram_files");

          const lookUp =
            (method) =>
            async (...args) => {
              try {
                return await files[method](...args);
              } catch (error) {
                if (error.name === "TypeMismatchError") {
                  count += 1;
                  change(count);
                }

                throw error;
              }
            };

          return {
            getDirectoryHandle: async () => ({
              ...files,
              getDirectoryHandle: lookUp("getDirectoryHandle"),
              getFileHandle: lookUp("getFileHandle"),
            }),
          };
        },
      });
    };

    const files = () => opfs.files.get("hologram_files");

    it("is found by readFile()", async () => {
      afterMismatch((count) => {
        if (count === 1) {
          files().set("dir", "new");
        }
      });

      assert.deepStrictEqual(
        await FileSystem.readFile("dir"),
        ok(Bitstring.fromBytes(new TextEncoder().encode("new"))),
      );
    });

    it("is found by info()", async () => {
      afterMismatch((count) => {
        if (count === 1) {
          files().set("dir", "new");
        }
      });

      const [, info] = Type.tupleToArray(await FileSystem.info("dir"));

      assert.deepStrictEqual(Type.tupleGet(info, 2), Type.atom("regular"));
    });

    it("is found as a directory, when it changes back", async () => {
      afterMismatch((count) => {
        if (count <= 2) {
          files().set("dir", count === 1 ? "new" : new Map());
        }
      });

      assert.deepStrictEqual(
        await FileSystem.listDirectory("dir"),
        ok(Type.list()),
      );
    });

    it("is looked up only twice", async () => {
      let lookups;

      afterMismatch((count) => {
        lookups = count;
        files().set("dir", count % 2 === 1 ? "new" : new Map());
      });

      assert.deepStrictEqual(
        await FileSystem.readFile("dir"),
        error("enotdir"),
      );

      assert.equal(lookups, 4);
    });
  });

  describe("before the first write", () => {
    beforeEach(() => {
      opfs.files.delete("hologram_files");
    });

    it("the directory of the app's files is there, and empty", async () => {
      const [status] = Type.tupleToArray(await FileSystem.info(FILES));

      assert.deepStrictEqual(status, Type.atom("ok"));

      assert.deepStrictEqual(
        await FileSystem.listDirectory(FILES),
        ok(Type.list()),
      );
    });

    it("nothing is in it", async () => {
      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        error("enoent"),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile(`${FILES}/dir/a.txt`),
        error("enoent"),
      );
    });

    it("reading doesn't make it", async () => {
      await FileSystem.listDirectory(FILES);

      assert.isFalse(opfs.files.has("hologram_files"));
    });
  });

  describe("errors of the browser", () => {
    const reasons = {
      AbortError: "eio",
      InvalidModificationError: "eexist",
      NoModificationAllowedError: "ebusy",
      NotAllowedError: "eacces",
      NotFoundError: "enoent",
      NotReadableError: "eio",
      QuotaExceededError: "enospc",
      SecurityError: "eacces",
      TypeMismatchError: "enotdir",
      UnknownError: "eio",
    };

    for (const [name, reason] of Object.entries(reasons)) {
      it(name, async () => {
        setStorage({
          getDirectory: () => Promise.reject(new DOMException("", name)),
        });

        const result = await FileSystem.readFile("a.txt");

        assert.deepStrictEqual(result, error(reason));
      });
    }

    it("a name that the browser doesn't accept", async () => {
      const files = {
        getFileHandle: () => Promise.reject(new TypeError("Name not allowed")),
      };

      const root = {getDirectoryHandle: async () => files};
      setStorage({getDirectory: async () => root});

      const result = await FileSystem.readFile("a.txt");

      assert.deepStrictEqual(result, error("einval"));
    });

    it("an error that isn't the browser's is thrown", async () => {
      const bug = new TypeError("my bug");
      setStorage({getDirectory: () => Promise.reject(bug)});

      let thrown;

      try {
        await FileSystem.readFile("a.txt");
      } catch (error) {
        thrown = error;
      }

      assert.equal(thrown, bug);
    });

    // Without a secure context a page has no storage at all.
    for (const [label, storage] of [
      ["no OPFS", {}],
      ["no storage", undefined],
    ]) {
      it(label, async () => {
        setStorage(storage);

        for (const path of ["a.txt", `${FILES}/dir/b.txt`]) {
          assert.deepStrictEqual(
            await FileSystem.readFile(path),
            error("enotsup"),
          );

          assert.deepStrictEqual(await FileSystem.info(path), error("enotsup"));
        }

        assert.deepStrictEqual(
          await FileSystem.listDirectory(FILES),
          error("enotsup"),
        );
      });
    }

    it("the directories in memory are there without OPFS", async () => {
      setStorage(undefined);

      assert.deepStrictEqual(
        await FileSystem.listDirectory("/"),
        ok(charlists(["$hologram"])),
      );

      assert.deepStrictEqual(
        await FileSystem.listDirectory("/$hologram"),
        ok(charlists(["drops", "files"])),
      );

      for (const path of ["/", "/$hologram", FILES]) {
        const [status] = Type.tupleToArray(await FileSystem.info(path));

        assert.deepStrictEqual(status, Type.atom("ok"));
      }
    });
  });

  describe("what was dropped on the page", () => {
    const MODIFIED_AT = Date.UTC(2026, 6, 1, 12, 30, 15, 999);

    const file = (name, content) =>
      new File([content], name, {lastModified: MODIFIED_AT});

    const text = (content) =>
      ok(Bitstring.fromBytes(new TextEncoder().encode(content)));

    const info = (size, type, time, mode, userId = 1000) =>
      ok(
        Type.tuple([
          Type.atom("file_info"),
          Type.integer(size),
          Type.atom(type),
          Type.atom("read"),
          ...Array(3).fill(Type.integer(time)),
          Type.integer(mode),
          Type.integer(1),
          ...Array(3).fill(Type.integer(0)),
          ...Array(2).fill(Type.integer(userId)),
        ]),
      );

    beforeEach(() => {
      DroppedFileRegistry.put("id_1", droppedFile(file("notes.txt", "note")));

      DroppedFileRegistry.put(
        "id_2",
        droppedFolder("photos", [
          file("a.png", "aa"),
          file("b.png", "bbb"),
          file("c.png", "cccc"),
          droppedFolder("sub", [file("d.png", "ddddd")]),
          droppedFolder("empty", []),
        ]),
      );
    });

    const readable = [
      [`${DROPS}/id_1/notes.txt`, "note"],
      [`/$hologram//./drops/id_2/../id_1/notes.txt`, "note"],
      ["../drops/id_1/notes.txt", "note"],
      [`${DROPS}/id_2/photos/b.png`, "bbb"],
      [`${DROPS}/id_2/photos/sub/d.png`, "ddddd"],
      [`${DROPS}/id_2/photos/sub/../a.png`, "aa"],
      [`${DROPS}/../files/a.txt`, "a"],
    ];

    for (const [path, content] of readable) {
      it(`${path} leads to a file`, async () => {
        assert.deepStrictEqual(await FileSystem.readFile(path), text(content));
      });
    }

    const failing = [
      ["/$hologram", "eisdir"],
      [DROPS, "eisdir"],
      [`${DROPS}/id_1`, "eisdir"],
      [`${DROPS}/id_2/photos`, "eisdir"],
      [`${DROPS}/id_2/photos/sub/`, "eisdir"],
      ["/$hologram/nonexistent", "enoent"],
      [`${DROPS}/nonexistent`, "enoent"],
      [`${DROPS}/nonexistent/notes.txt`, "enoent"],
      [`${DROPS}/id_1/nonexistent`, "enoent"],
      [`${DROPS}/id_2/notes.txt`, "enoent"],
      [`${DROPS}/id_2/photos/nonexistent`, "enoent"],
      [`${DROPS}/id_2/photos/nonexistent/d.png`, "enoent"],
      ["dir/$hologram", "enoent"],
      [`${DROPS}/id_1/notes.txt/`, "enotdir"],
      [`${DROPS}/id_1/notes.txt/b`, "enotdir"],
      [`${DROPS}/id_2/photos/a.png/`, "enotdir"],
      [`${DROPS}/id_2/photos/a.png/b`, "enotdir"],
    ];

    for (const [path, reason] of failing) {
      it(`${path} gives ${reason}`, async () => {
        assert.deepStrictEqual(await FileSystem.readFile(path), error(reason));
      });
    }

    const listed = [
      ["/$hologram", ["drops", "files"]],
      [DROPS, ["id_1", "id_2"]],
      [`${DROPS}/id_1`, ["notes.txt"]],
      [`${DROPS}/id_2`, ["photos"]],
      // More entries than the stand-in gives in one batch
      [`${DROPS}/id_2/photos`, ["a.png", "b.png", "c.png", "sub", "empty"]],
      [`${DROPS}/id_2/photos/sub`, ["d.png"]],
      [`${DROPS}/id_2/photos/empty`, []],
    ];

    for (const [path, names] of listed) {
      it(`${path} is listed`, async () => {
        const result = await FileSystem.listDirectory(path);

        assert.deepStrictEqual(result, ok(charlists(names)));
      });
    }

    it("a folder is listed in full each time", async () => {
      const path = `${DROPS}/id_2/photos`;

      assert.deepStrictEqual(
        await FileSystem.listDirectory(path),
        await FileSystem.listDirectory(path),
      );
    });

    it("a file isn't listed", async () => {
      assert.deepStrictEqual(
        await FileSystem.listDirectory(`${DROPS}/id_2/photos/a.png`),
        error("enotdir"),
      );
    });

    it("the directory for it is there before the first drop", async () => {
      DroppedFileRegistry.entries = new Map();

      const result = await FileSystem.listDirectory(DROPS);

      assert.deepStrictEqual(result, ok(Type.list()));
    });

    const modifiedAt = Math.floor(MODIFIED_AT / 1000);

    const infos = [
      ["/", info(0, "directory", 0, 0o40755, 0)],
      ["/$hologram", info(0, "directory", 0, 0o40755)],
      [DROPS, info(0, "directory", 0, 0o40755)],
      [`${DROPS}/id_1`, info(0, "directory", 0, 0o40755)],
      [`${DROPS}/id_1/notes.txt`, info(4, "regular", modifiedAt, 0o100644)],
      [`${DROPS}/id_2/photos`, info(0, "directory", 0, 0o40755)],
      [`${DROPS}/id_2/photos/b.png`, info(3, "regular", modifiedAt, 0o100644)],
    ];

    for (const [path, expected] of infos) {
      it(`${path} is read-only`, async () => {
        assert.deepStrictEqual(await FileSystem.info(path), expected);
      });
    }

    it("the working directory can be in a dropped folder", async () => {
      const path = `${DROPS}/id_2/photos/sub`;

      assert.deepStrictEqual(
        await FileSystem.setWorkingDirectory(path),
        ok(Type.charlist(path)),
      );

      assert.deepStrictEqual(await FileSystem.readFile("d.png"), text("ddddd"));

      assert.deepStrictEqual(
        await FileSystem.readFile("../../../id_1/notes.txt"),
        text("note"),
      );
    });

    it("is there without OPFS", async () => {
      setStorage(undefined);

      assert.deepStrictEqual(
        await FileSystem.readFile(`${DROPS}/id_1/notes.txt`),
        text("note"),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile(`${DROPS}/../files/a.txt`),
        error("enotsup"),
      );
    });

    it("a File without an entry", async () => {
      DroppedFileRegistry.put("id_1", file("plain.txt", "plain"));

      const path = `${DROPS}/id_1/plain.txt`;

      assert.deepStrictEqual(await FileSystem.readFile(path), text("plain"));

      assert.deepStrictEqual(
        await FileSystem.info(path),
        info(5, "regular", modifiedAt, 0o100644),
      );
    });

    it("a file that changed after the drop", async () => {
      const contents = ["note", "changed"];
      const entry = droppedFile(file("notes.txt", ""));

      entry.file = (resolve) => resolve(file("notes.txt", contents.shift()));

      DroppedFileRegistry.put("id_1", entry);

      const path = `${DROPS}/id_1/notes.txt`;

      assert.deepStrictEqual(await FileSystem.readFile(path), text("note"));
      assert.deepStrictEqual(await FileSystem.readFile(path), text("changed"));
    });

    it("names with a backslash or letters past ASCII", async () => {
      DroppedFileRegistry.put(
        "id_2",
        droppedFolder("zdjęcia", [
          file("a.png", "aa"),
          file("ż.png", "z"),
          file("b\\c.png", "bc"),
          droppedFolder("d\\e", [file("ł.png", "l")]),
        ]),
      );

      const path = `${DROPS}/id_2/zdjęcia`;

      const contents = {
        "ż.png": text("z"),
        "b\\c.png": text("bc"),
        "d\\e/ł.png": text("l"),
        "d\\e": error("eisdir"),
        "b\\c.png/f": error("enotdir"),
        "f\\g.png": error("enoent"),
      };

      for (const [name, expected] of Object.entries(contents)) {
        assert.deepStrictEqual(
          await FileSystem.readFile(`${path}/${name}`),
          expected,
        );
      }

      assert.deepStrictEqual(
        await FileSystem.listDirectory(path),
        ok(charlists(["a.png", "ż.png", "b\\c.png", "d\\e"])),
      );
    });

    it("a file that can't be read anymore", async () => {
      const removed = file("notes.txt", "note");

      removed.arrayBuffer = () =>
        Promise.reject(new DOMException("", "NotFoundError"));

      DroppedFileRegistry.put("id_1", removed);

      assert.deepStrictEqual(
        await FileSystem.readFile(`${DROPS}/id_1/notes.txt`),
        error("enoent"),
      );
    });

    it("a file that was deleted after the drop", async () => {
      const entry = droppedFile(file("notes.txt", "note"));

      entry.file = (_resolve, reject) =>
        reject(new DOMException("", "NotFoundError"));

      DroppedFileRegistry.put("id_1", entry);

      const path = `${DROPS}/id_1/notes.txt`;

      assert.deepStrictEqual(await FileSystem.readFile(path), error("enoent"));
      assert.deepStrictEqual(await FileSystem.info(path), error("enoent"));
    });

    // A File whose content, and the one of each part of it that isn't empty, fails to be read.
    const unreadableFile = (name, content, errorName) => {
      const unreadable = file(name, content);

      const fail = () => Promise.reject(new DOMException("", errorName));

      unreadable.slice = (start, end) => {
        const part = file(name, content).slice(start, end);

        if (part.size > 0) {
          part.arrayBuffer = fail;
        }

        return part;
      };

      if (content !== "") {
        unreadable.arrayBuffer = fail;
      }

      return unreadable;
    };

    // Firefox gives a File for a deleted file, which fails with an AbortError. In Chrome a File without
    // an entry fails with a NotFoundError.
    for (const errorName of ["AbortError", "NotFoundError"]) {
      it(`a deleted file whose File fails with ${errorName}`, async () => {
        const deleted = unreadableFile("notes.txt", "note", errorName);

        DroppedFileRegistry.put("id_1", droppedFile(deleted));
        DroppedFileRegistry.put("id_2", droppedFolder("photos", [deleted]));
        DroppedFileRegistry.put("id_3", deleted);

        for (const path of [
          `${DROPS}/id_1/notes.txt`,
          `${DROPS}/id_2/photos/notes.txt`,
          `${DROPS}/id_3/notes.txt`,
        ]) {
          assert.deepStrictEqual(await FileSystem.info(path), error("enoent"));

          assert.deepStrictEqual(
            await FileSystem.readFile(path),
            error("enoent"),
          );
        }
      });
    }

    it("a deleted file that was empty is still there in Firefox", async () => {
      const deleted = unreadableFile("notes.txt", "", "AbortError");
      DroppedFileRegistry.put("id_1", droppedFile(deleted));

      assert.deepStrictEqual(
        await FileSystem.info(`${DROPS}/id_1/notes.txt`),
        info(0, "regular", modifiedAt, 0o100644),
      );
    });

    it("a file that is there but can't be read", async () => {
      const unreadable = unreadableFile(
        "notes.txt",
        "note",
        "NotReadableError",
      );
      DroppedFileRegistry.put("id_1", droppedFile(unreadable));

      const path = `${DROPS}/id_1/notes.txt`;

      assert.deepStrictEqual(
        await FileSystem.info(path),
        info(4, "regular", modifiedAt, 0o100644),
      );

      assert.deepStrictEqual(await FileSystem.readFile(path), error("eio"));
    });

    it("listing a folder doesn't read its files", async () => {
      const deleted = unreadableFile("a.png", "aa", "AbortError");
      DroppedFileRegistry.put("id_2", droppedFolder("photos", [deleted]));

      assert.deepStrictEqual(
        await FileSystem.listDirectory(`${DROPS}/id_2/photos`),
        ok(charlists(["a.png"])),
      );
    });

    // A folder whose entries fail to be read.
    const unreadableFolder = (errorName) => {
      const folder = droppedFolder("photos", []);

      folder.createReader = () => ({
        readEntries: (_resolve, reject) =>
          reject(new DOMException("", errorName)),
      });

      return folder;
    };

    // Chrome gives the first one, and Firefox the second.
    for (const errorName of ["NotFoundError", "InvalidStateError"]) {
      it(`a folder that was deleted after the drop, with ${errorName}`, async () => {
        DroppedFileRegistry.put("id_2", unreadableFolder(errorName));

        const path = `${DROPS}/id_2/photos`;
        const {workingDirectory} = ERTS;

        assert.deepStrictEqual(await FileSystem.info(path), error("enoent"));

        // A name that is too long isn't the error when its directory is gone.
        assert.deepStrictEqual(
          await FileSystem.readFile(`${path}/${"a".repeat(256)}`),
          error("enoent"),
        );

        assert.deepStrictEqual(
          await FileSystem.listDirectory(path),
          error("enoent"),
        );

        assert.deepStrictEqual(
          await FileSystem.setWorkingDirectory(path),
          error("enoent"),
        );

        for (const name of ["new.txt", ".", "./", ".."]) {
          assert.deepStrictEqual(
            await FileSystem.writeFile(`${path}/${name}`, new Uint8Array([1])),
            error("enoent"),
          );
        }

        assert.equal(ERTS.workingDirectory, workingDirectory);
      });

      it(`the parent of a folder that was deleted after the drop, with ${errorName}`, async () => {
        DroppedFileRegistry.put("id_2", unreadableFolder(errorName));

        const path = `${DROPS}/id_2/photos/..`;
        const {workingDirectory} = ERTS;

        assert.deepStrictEqual(await FileSystem.info(path), error("enoent"));

        assert.deepStrictEqual(
          await FileSystem.setWorkingDirectory(path),
          error("enoent"),
        );

        assert.equal(ERTS.workingDirectory, workingDirectory);
      });
    }

    it("a folder that is there but can't be read", async () => {
      DroppedFileRegistry.put("id_2", unreadableFolder("NotReadableError"));

      const path = `${DROPS}/id_2/photos`;

      assert.deepStrictEqual(
        await FileSystem.info(path),
        info(0, "directory", 0, 0o40755),
      );

      assert.deepStrictEqual(
        await FileSystem.listDirectory(path),
        error("eio"),
      );

      assert.deepStrictEqual(
        await FileSystem.setWorkingDirectory(path),
        ok(Type.charlist(path)),
      );

      assert.deepStrictEqual(
        await FileSystem.writeFile(`${path}/new.txt`, new Uint8Array([1])),
        error("erofs"),
      );
    });
  });

  describe("a lock that the browser dropped", () => {
    const bytes = (text) => new TextEncoder().encode(text);
    const files = () => opfs.files.get("hologram_files");

    const write = (path, text, opts) =>
      FileSystem.writeFile(path, bytes(text), opts);

    const install = (opts) => {
      const entries = files();

      opfs = installOpfs({droppableLocks: true, ...opts});
      opfs.files.set("hologram_files", entries);
    };

    // Does what Safari does when the user leaves the page and it keeps the page for the Back button.
    const leave = () => {
      window.dispatchEvent(new window.Event("pagehide"));
      opfs.dropLocks();
    };

    // Runs the function after the first call of a method of OPFS that the other function picks by its name
    // and arguments, and before the caller gets the result. Later calls are left alone.
    const afterCall = (isPicked, change) => {
      const {storage} = navigator;
      let isDone = false;

      const changeOnce = async (method, args) => {
        if (!isDone && isPicked(method, args)) {
          isDone = true;
          await change();
        }
      };

      const wrap = (target) => {
        const wrapped = {...target};

        for (const method of [
          "close",
          "createWritable",
          "getDirectoryHandle",
          "getFile",
          "getFileHandle",
          "removeEntry",
          "write",
        ]) {
          if (!target[method]) {
            continue;
          }

          wrapped[method] = async (...args) => {
            try {
              const result = await target[method](...args);

              return ["close", "getFile", "removeEntry", "write"].includes(
                method,
              )
                ? result
                : wrap(result);
            } finally {
              await changeOnce(method, args);
            }
          };
        }

        if (target.keys) {
          wrapped.keys = async function* () {
            yield* target.keys();
            await changeOnce("keys", []);
          };
        }

        return wrapped;
      };

      setStorage({
        getDirectory: async () => wrap(await storage.getDirectory()),
      });
    };

    const looksUp =
      (name) =>
      (method, [entryName, opts]) =>
        method === "getFileHandle" && entryName === name && !opts?.create;

    const makes =
      (name) =>
      (method, [entryName, opts]) =>
        ["getDirectoryHandle", "getFileHandle"].includes(method) &&
        entryName === name &&
        Boolean(opts?.create);

    const calls = (name) => (method) => method === name;

    beforeEach(async () => {
      install();

      // Opening it uses OPFS too, and the functions above would take those calls for the ones of an operation.
      await FileInfoStore.open();
    });

    describe("an append runs again, and keeps the one of another tab, when it was lost after", () => {
      for (const [label, isPicked] of [
        ["the lookup", looksUp],
        ["making the file", makes],
        ["createWritable()", () => calls("createWritable")],
        ["write()", () => calls("write")],
      ]) {
        for (const [path, old] of [
          ["a.txt", "a"],
          ["new.txt", ""],
        ]) {
          it(`${label}, ${path}`, async () => {
            afterCall(isPicked(path), async () => {
              leave();
              await callFromAnotherTab(() =>
                write(path, "-other", {append: true}),
              );
            });

            assert.deepStrictEqual(
              await write(path, "-own", {append: true}),
              ok(Type.nil()),
            );

            assert.deepStrictEqual(await tree(), {
              ...TREE,
              [path]: `${old}-other-own`,
            });
          });
        }
      }
    });

    it("an append isn't run again when it was lost after the call of close()", async () => {
      afterCall(calls("close"), async () => {
        leave();
        await callFromAnotherTab(() =>
          write("a.txt", "-other", {append: true}),
        );
      });

      assert.deepStrictEqual(
        await write("a.txt", "-own", {append: true}),
        ok(Type.nil()),
      );

      assert.equal((await tree())["a.txt"], "a-own-other");
    });

    it("an append to a file in a folder runs again, and keeps the one of another tab", async () => {
      afterCall(calls("createWritable"), async () => {
        leave();
        await callFromAnotherTab(() =>
          write("dir/b.txt", "-other", {append: true}),
        );
      });

      assert.deepStrictEqual(
        await write("dir/b.txt", "-own", {append: true}),
        ok(Type.nil()),
      );

      assert.equal((await tree()).dir["b.txt"], "bb-other-own");
    });

    it("is noticed without a pagehide event", async () => {
      afterCall(calls("createWritable"), async () => {
        opfs.dropLocks();
        await callFromAnotherTab(() =>
          write("a.txt", "-other", {append: true}),
        );
      });

      assert.deepStrictEqual(
        await write("a.txt", "-own", {append: true}),
        ok(Type.nil()),
      );

      assert.equal((await tree())["a.txt"], "a-other-own");
    });

    it("is noticed before the promise of the lock is rejected", async () => {
      afterCall(calls("createWritable"), () => {
        window.dispatchEvent(new window.Event("pagehide"));
        // The write of another tab
        files().set("a.txt", "a-other");
      });

      assert.deepStrictEqual(
        await write("a.txt", "-own", {append: true}),
        ok(Type.nil()),
      );

      assert.equal((await tree())["a.txt"], "a-other-own");
    });

    it("a pagehide event without a loss does no harm", async () => {
      afterCall(calls("createWritable"), () =>
        window.dispatchEvent(new window.Event("pagehide")),
      );

      const results = await Promise.all([
        write("a.txt", "-first", {append: true}),
        write("new.txt", "second", {exclusive: true}),
      ]);

      assert.deepStrictEqual(results, [ok(Type.nil()), ok(Type.nil())]);

      assert.deepStrictEqual(await tree(), {
        ...TREE,
        "a.txt": "a-first",
        "new.txt": "second",
      });
    });

    it("an append isn't run again when it was lost before close() is done", async () => {
      install({holdCommits: true});

      const result = write("a.txt", "-own", {append: true});

      while (opfs.heldCommits.length === 0) {
        await new Promise((resolve) => setTimeout(resolve));
      }

      leave();
      opfs.heldCommits.shift().succeed();

      assert.deepStrictEqual(await result, ok(Type.nil()));
      assert.equal((await tree())["a.txt"], "a-own");
      assert.equal(opfs.commits.length, 1);
    });

    it("a change runs again each time", async () => {
      const {locks} = navigator;
      let requestCount = 0;

      setLocks({
        request: (...args) => {
          requestCount += 1;

          return locks.request(...args);
        },
      });

      afterCall(calls("write"), leave);
      afterCall(calls("createWritable"), leave);
      afterCall(makes("new.txt"), leave);

      assert.deepStrictEqual(
        await write("new.txt", "new", {exclusive: true}),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "new"});

      // The first loss ends the first run, and the other two the second one.
      assert.equal(requestCount, 3);
    });

    it("a run that lost the lock doesn't open the file any more", async () => {
      afterCall(makes("new.txt"), leave);

      const isOpened = [];

      wrapFiles((handle) => ({
        ...handle,
        createWritable: (...args) => {
          isOpened.push(true);

          return handle.createWritable(...args);
        },
      }));

      await write("new.txt", "new");

      assert.deepStrictEqual(isOpened, [true]);
    });

    for (const [label, lose] of [
      ["with a pagehide event", () => leave()],
      ["without one", () => opfs.dropLocks()],
    ]) {
      it(`a request that waits is made again, ${label}`, async () => {
        const {promise, resolve: release} = Promise.withResolvers();

        // Another tab has the lock of each file.
        const holding = Promise.all(
          ["hologram_files/A.TXT", "hologram_files/NEW.TXT"].map((name) =>
            navigator.locks.request(name, () => promise).catch(() => {}),
          ),
        );

        const results = [
          write("new.txt", "new"),
          FileSystem.deleteFile("a.txt"),
        ];

        // Time for the holders to get the locks.
        await new Promise((resolve) => setTimeout(resolve));
        lose();
        release();
        await holding;

        assert.deepStrictEqual(await Promise.all(results), [
          ok(Type.nil()),
          ok(Type.nil()),
        ]);

        assert.deepStrictEqual(await tree(), {dir: TREE.dir, "new.txt": "new"});
      });
    }

    it("a request that fails for another reason gives its error", async () => {
      setLocks({
        request: () => Promise.reject(new DOMException("", "SecurityError")),
      });

      assert.deepStrictEqual(await write("new.txt", "new"), error("eacces"));
    });

    describe("exclusive", () => {
      const writeExclusive = () => write("new.txt", "own", {exclusive: true});

      it("takes the empty file that the first run made as its own", async () => {
        afterCall(makes("new.txt"), leave);

        assert.deepStrictEqual(await writeExclusive(), ok(Type.nil()));
        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "own"});
      });

      it("a file that another tab filled in the meantime", async () => {
        afterCall(makes("new.txt"), async () => {
          leave();
          await callFromAnotherTab(() => write("new.txt", "other"));
        });

        assert.deepStrictEqual(await writeExclusive(), error("eexist"));
        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "other"});
      });

      it("a file that another tab replaced with a directory in the meantime", async () => {
        afterCall(makes("new.txt"), async () => {
          leave();
          await callFromAnotherTab(() => FileSystem.deleteFile("new.txt"));
          await callFromAnotherTab(() => FileSystem.makeDirectory("new.txt"));
        });

        assert.deepStrictEqual(await writeExclusive(), error("eexist"));
        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": {}});
      });

      it("an empty file that another tab made before the first run did", async () => {
        afterCall(looksUp("new.txt"), async () => {
          leave();
          await callFromAnotherTab(() => write("new.txt", ""));
        });

        assert.deepStrictEqual(await writeExclusive(), error("eexist"));
        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": ""});
      });
    });

    describe("a loss right before the entry is made", () => {
      // The last call of OPFS before that one is the one for the directory of the app's files.
      const loseBefore = (change) =>
        afterCall(makes("hologram_files"), async () => {
          leave();
          await callFromAnotherTab(change);
        });

      it("an exclusive write finds the empty file of another tab", async () => {
        loseBefore(() => write("new.txt", ""));

        assert.deepStrictEqual(
          await write("new.txt", "own", {exclusive: true}),
          error("eexist"),
        );

        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": ""});
      });

      it("makeDirectory() finds the directory of another tab", async () => {
        loseBefore(() => FileSystem.makeDirectory("new"));

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("new"),
          error("eexist"),
        );
      });
    });

    describe("a write that fails", () => {
      const failWrites = () =>
        wrapFiles((handle) => ({
          ...handle,
          createWritable: async (...args) => ({
            ...(await handle.createWritable(...args)),
            write: () =>
              Promise.reject(new DOMException("", "QuotaExceededError")),
          }),
        }));

      it("after the loss leaves no file", async () => {
        afterCall(makes("new.txt"), () => {
          leave();
          failWrites();
        });

        assert.deepStrictEqual(await write("new.txt", "new"), error("enospc"));
        assert.deepStrictEqual(await tree(), TREE);
      });

      it("after the loss leaves the file that another tab filled", async () => {
        afterCall(makes("new.txt"), async () => {
          leave();
          await callFromAnotherTab(() => write("new.txt", "other"));
          failWrites();
        });

        assert.deepStrictEqual(await write("new.txt", "new"), error("enospc"));
        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "other"});
      });

      it("before the loss doesn't take the file of another tab as its own", async () => {
        const {storage} = navigator;

        failWrites();

        // The cleanup has removed the file when the lock is lost.
        afterCall(calls("removeEntry"), async () => {
          leave();
          setStorage(storage);
          await callFromAnotherTab(() => write("new.txt", ""));
        });

        assert.deepStrictEqual(
          await write("new.txt", "own", {exclusive: true}),
          error("eexist"),
        );

        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": ""});
      });

      it("because of the loss runs again, and doesn't remove the file of another tab", async () => {
        const {storage} = navigator;

        failWrites();

        afterCall(calls("write"), async () => {
          leave();
          setStorage(storage);
          await callFromAnotherTab(() => write("new.txt", "other"));
        });

        assert.deepStrictEqual(
          await write("new.txt", "-own", {append: true}),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "other-own"});
      });
    });

    describe("deleteFile()", () => {
      it("runs again when it was lost before the file was removed", async () => {
        afterCall(looksUp("a.txt"), async () => {
          leave();
          await callFromAnotherTab(() => FileSystem.deleteFile("a.txt"));
          await callFromAnotherTab(() => FileSystem.makeDirectory("a.txt"));
        });

        assert.deepStrictEqual(
          await FileSystem.deleteFile("a.txt"),
          error("eperm"),
        );

        assert.deepStrictEqual(await tree(), {...TREE, "a.txt": {}});
      });

      it("isn't run again when it was lost after that", async () => {
        afterCall(calls("removeEntry"), async () => {
          leave();
          await callFromAnotherTab(() => write("a.txt", "other"));
        });

        assert.deepStrictEqual(
          await FileSystem.deleteFile("a.txt"),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {...TREE, "a.txt": "other"});
      });
    });

    describe("deleteDirectory()", () => {
      beforeEach(() => files().set("empty", new Map()));

      it("runs again when it was lost before the directory was removed", async () => {
        afterCall(calls("keys"), async () => {
          leave();
          await callFromAnotherTab(() => FileSystem.deleteDirectory("empty"));
          await callFromAnotherTab(() => write("empty", "other"));
        });

        assert.deepStrictEqual(
          await FileSystem.deleteDirectory("empty"),
          error("enotdir"),
        );

        assert.deepStrictEqual(await tree(), {...TREE, empty: "other"});
      });

      it("isn't run again when it was lost after that", async () => {
        afterCall(calls("removeEntry"), leave);

        assert.deepStrictEqual(
          await FileSystem.deleteDirectory("empty"),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), TREE);
      });
    });

    describe("makeDirectory()", () => {
      it("runs again when it was lost before the directory was made", async () => {
        afterCall(looksUp("new"), async () => {
          leave();
          await callFromAnotherTab(() => FileSystem.makeDirectory("new"));
        });

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("new"),
          error("eexist"),
        );
      });

      it("isn't run again when it was lost after that", async () => {
        afterCall(makes("new"), leave);

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("new"),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {...TREE, new: {}});
      });

      it("runs again when it was lost while the directory of the app's files was made", async () => {
        opfs.files.delete("hologram_files");
        afterCall(makes("hologram_files"), leave);

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("new"),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {new: {}});
      });

      for (const [label, lose] of [
        ["with the locks", () => {}],
        ["after the locks were lost", leave],
      ]) {
        it(`keeps the times that another tab set right after the directory was made, ${label}`, async () => {
          afterCall(makes("new"), async () => {
            lose();
            await putEntry(["new"], ENTRY_1);
          });

          assert.deepStrictEqual(
            await FileSystem.makeDirectory("new"),
            ok(Type.nil()),
          );

          assert.deepStrictEqual(await getEntry(["new"]), ENTRY_1);
        });
      }
    });

    describe("the stored info", () => {
      const NOW = Date.UTC(2026, 10, 11, 12, 13, 14, 555);

      beforeEach(() => sinon.stub(Date, "now").returns(NOW));

      it("that another tab put for a new file stays when the write runs again", async () => {
        await putEntry([], ENTRY_1);

        afterCall(makes("new.txt"), async () => {
          leave();
          await putEntry(["new.txt"], ENTRY_2);
        });

        assert.deepStrictEqual(await write("new.txt", "new"), ok(Type.nil()));
        assert.deepStrictEqual(await getEntry(["new.txt"]), ENTRY_2);

        assert.deepStrictEqual(await getEntry([]), {
          changedAt: NOW,
          modifiedAt: NOW,
        });
      });

      it("of the folder gets the times of a new file that another tab filled before the write runs again", async () => {
        await putEntry([], ENTRY_1);

        afterCall(makes("new.txt"), async () => {
          leave();
          await callFromAnotherTab(() =>
            write("new.txt", "-other", {append: true}),
          );
        });

        assert.deepStrictEqual(
          await write("new.txt", "-own", {append: true}),
          ok(Type.nil()),
        );

        assert.equal((await tree())["new.txt"], "-other-own");

        assert.deepStrictEqual(await getEntry([]), {
          changedAt: NOW,
          modifiedAt: NOW,
        });
      });

      it("of the folder isn't changed by a write that finds the file of another tab after its own was removed", async () => {
        const {storage} = navigator;
        await putEntry([], ENTRY_1);

        // The first run makes the file, and can't write to it.
        wrapFiles((handle) => ({
          ...handle,
          createWritable: async (...args) => ({
            ...(await handle.createWritable(...args)),
            write: () =>
              Promise.reject(new DOMException("", "QuotaExceededError")),
          }),
        }));

        afterCall(calls("removeEntry"), async () => {
          leave();
          setStorage(storage);
          await callFromAnotherTab(() => write("new.txt", "other"));

          // Other times than the ones that the write of the other tab set.
          await putEntry([], ENTRY_2);
        });

        assert.deepStrictEqual(
          await write("new.txt", "-own", {append: true}),
          ok(Type.nil()),
        );

        assert.equal((await tree())["new.txt"], "other-own");
        assert.deepStrictEqual(await getEntry([]), ENTRY_2);
      });

      it("is put for a new folder when the page was put away for the Back button meanwhile", async () => {
        await putEntry([], ENTRY_1);
        const {clear} = FileInfoStore.prototype;
        let isLeft = false;

        sinon.stub(FileInfoStore.prototype, "clear").callsFake(function (
          ...args
        ) {
          const cleared = clear.apply(this, args);

          if (!isLeft) {
            isLeft = true;
            leaveAndReturn();
            opfs.dropLocks();
          }

          return cleared;
        });

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("new"),
          ok(Type.nil()),
        );

        const times = {changedAt: NOW, modifiedAt: NOW};
        assert.deepStrictEqual(await getEntry(["new"]), times);
        assert.deepStrictEqual(await getEntry([]), times);
      });

      it("isn't changed when the locks were lost right after the file was written", async () => {
        await putEntry([], ENTRY_1);
        afterCall(calls("close"), leave);

        assert.deepStrictEqual(
          await write("new.txt", "-own", {append: true}),
          ok(Type.nil()),
        );

        assert.equal((await tree())["new.txt"], "-own");
        assert.deepStrictEqual(await getEntry([]), ENTRY_1);
      });

      it("doesn't make an append run again when changing it fails after the loss", async () => {
        const update = sinon
          .stub(FileInfoStore.prototype, "update")
          .callsFake(async () => {
            leave();

            throw new DOMException("", "AbortError");
          });

        assert.deepStrictEqual(
          await write("new.txt", "-own", {append: true}),
          ok(Type.nil()),
        );

        assert.equal((await tree())["new.txt"], "-own");
        assert.equal(update.callCount, 1);
      });
    });

    it("readFile() reads again", async () => {
      // As in Safari, where the read of a file that was replaced doesn't fail.
      install({readReplacedFiles: true});

      // An empty file is read only under the lock.
      files().set("a.txt", "");
      let fileCount = 0;

      afterCall(
        (method) => method === "getFile" && ++fileCount === 2,
        async () => {
          leave();
          await callFromAnotherTab(() => write("a.txt", "other"));
        },
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        ok(Bitstring.fromBytes(bytes("other"))),
      );
    });
  });

  describe("deleteDirectory()", () => {
    const files = () => opfs.files.get("hologram_files");

    beforeEach(() => {
      files().set("empty", new Map());
      files().get("dir").set("empty", new Map());
    });

    for (const path of [
      "empty",
      "empty/",
      "empty//",
      `${FILES}/empty`,
      "dir/sub/../../empty",
    ]) {
      it(`removes ${path}`, async () => {
        assert.deepStrictEqual(
          await FileSystem.deleteDirectory(path),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {
          ...TREE,
          dir: {...TREE.dir, empty: {}},
        });
      });
    }

    it("removes a directory in another one", async () => {
      assert.deepStrictEqual(
        await FileSystem.deleteDirectory("dir/empty"),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {...TREE, empty: {}});
    });

    it("removes an empty working directory", async () => {
      ERTS.workingDirectory = `${FILES}/empty`;

      assert.deepStrictEqual(
        await FileSystem.deleteDirectory("../empty"),
        ok(Type.nil()),
      );

      assert.isFalse(files().has("empty"));

      assert.deepStrictEqual(
        await FileSystem.listDirectory("."),
        error("enoent"),
      );
    });

    describe("errors", () => {
      beforeEach(putDrops);

      for (const [path, reason] of [
        // A path that leads to a directory but doesn't name it
        ["/", "ebusy"],
        ["//", "ebusy"],
        [".", "einval"],
        ["empty/.", "einval"],
        ["empty/./", "einval"],
        ["/.", "einval"],
        [`${DROPS}/.`, "einval"],
        ["..", "eexist"],
        ["/..", "eexist"],
        ["dir/empty/..", "eexist"],
        [`${DROPS}/..`, "eexist"],
        ["a.txt/.", "enotdir"],
        ["a.txt/..", "enotdir"],
        ["nonexistent/.", "enoent"],
        ["nonexistent/..", "enoent"],
        // The working directory
        ["empty/..", "einval"],
        // A directory with entries
        ["dir", "eexist"],
        ["dir/", "eexist"],
        ["dir/sub", "eexist"],
        // A file
        ["a.txt", "enotdir"],
        ["a.txt/", "enotdir"],
        ["a.txt/empty", "enotdir"],
        // Nothing there
        ["nonexistent", "enoent"],
        ["nonexistent/", "enoent"],
        ["nonexistent/empty", "enoent"],
        ["new\u{DCFF}", "enoent"],
        ["ż".repeat(128), "enametoolong"],
        ["/nonexistent", "enoent"],
        ["/nonexistent/", "enoent"],
        [`/${"ż".repeat(128)}`, "enametoolong"],
        // Read-only places
        ["/nonexistent/empty", "enoent"],
        ["/$hologram", "erofs"],
        [FILES, "erofs"],
        [`${FILES}/`, "erofs"],
        [DROPS, "erofs"],
        ["/$hologram/nonexistent", "erofs"],
        [`${DROPS}/id_1`, "erofs"],
        [`${DROPS}/nonexistent`, "erofs"],
        [`${DROPS}/id_1/notes.txt`, "erofs"],
        [`${DROPS}/id_2/photos`, "erofs"],
        [`${DROPS}/id_2/photos/${"ż".repeat(128)}`, "erofs"],
        [`${DROPS}/id_1/notes.txt/empty`, "enotdir"],
      ]) {
        it(`${JSON.stringify(path)} gives ${reason}`, async () => {
          const treeBefore = await tree();

          assert.deepStrictEqual(
            await FileSystem.deleteDirectory(path),
            error(reason),
          );

          assert.deepStrictEqual(await tree(), treeBefore);
        });
      }

      it("a working directory with entries", async () => {
        ERTS.workingDirectory = `${FILES}/dir`;

        for (const [path, reason] of [
          [`${FILES}/dir`, "einval"],
          ["../dir/", "einval"],
          ["sub/..", "einval"],
          ["sub", "eexist"],
          ["..", "eexist"],
        ]) {
          assert.deepStrictEqual(
            await FileSystem.deleteDirectory(path),
            error(reason),
          );
        }
      });

      it("the working directory is the one of the call's time", async () => {
        ERTS.workingDirectory = `${FILES}/dir`;
        const result = FileSystem.deleteDirectory("../dir");
        ERTS.workingDirectory = "/";

        assert.deepStrictEqual(await result, error("einval"));
      });
    });

    it("a directory with entries in Safari, which gives an UnknownError", async () => {
      const {storage} = navigator;

      setStorage({
        getDirectory: async () => {
          const root = await storage.getDirectory();
          const directory = await root.getDirectoryHandle("hologram_files");

          const removeEntry = async (name) => {
            if (files().get(name).size > 0) {
              throw new DOMException("", "UnknownError");
            }

            return directory.removeEntry(name);
          };

          return {
            getDirectoryHandle: async () => ({...directory, removeEntry}),
          };
        },
      });

      assert.deepStrictEqual(
        await FileSystem.deleteDirectory("dir"),
        error("eexist"),
      );

      assert.deepStrictEqual(
        await FileSystem.deleteDirectory("empty"),
        ok(Type.nil()),
      );
    });

    it("runs in the order of the calls", async () => {
      files().get("dir").get("sub").set("empty", new Map());

      assert.deepStrictEqual(
        await Promise.all([
          FileSystem.deleteFile("dir/sub/c.txt"),
          FileSystem.deleteDirectory("dir/sub/empty"),
          FileSystem.deleteDirectory("dir/sub"),
        ]),
        Array(3).fill(ok(Type.nil())),
      );

      assert.isFalse(files().get("dir").has("sub"));
    });

    it("before the first write", async () => {
      opfs.files.delete("hologram_files");

      assert.deepStrictEqual(
        await FileSystem.deleteDirectory("empty"),
        error("enoent"),
      );

      assert.isFalse(opfs.files.has("hologram_files"));
    });

    for (const [label, remove] of missingFeatures) {
      it(`without ${label}`, async () => {
        remove();

        for (const [path, reason] of [
          ["empty", "enotsup"],
          ["nonexistent", "enotsup"],
          [FILES, "erofs"],
          ["/", "ebusy"],
        ]) {
          assert.deepStrictEqual(
            await FileSystem.deleteDirectory(path),
            error(reason),
          );
        }

        assert.isTrue(files().has("empty"));
      });
    }
  });

  describe("deleteFile()", () => {
    for (const path of ["a.txt", `${FILES}/a.txt`, "dir/sub/../../a.txt"]) {
      it(`removes ${path}`, async () => {
        assert.deepStrictEqual(
          await FileSystem.deleteFile(path),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {dir: TREE.dir});
      });
    }

    it("removes a file in another directory", async () => {
      assert.deepStrictEqual(
        await FileSystem.deleteFile("dir/sub/c.txt"),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {
        "a.txt": "a",
        dir: {"b.txt": "bb", sub: {}},
      });
    });

    describe("errors", () => {
      beforeEach(putDrops);

      for (const [path, reason] of [
        // A path that leads to a directory but doesn't name it
        ["/", "eperm"],
        [".", "eperm"],
        ["..", "eperm"],
        ["dir/.", "eperm"],
        ["dir/..", "eperm"],
        [`${DROPS}/.`, "eperm"],
        ["a.txt/.", "enotdir"],
        ["a.txt/..", "enotdir"],
        ["nonexistent/.", "enoent"],
        // A directory
        ["dir", "eperm"],
        ["dir/", "eperm"],
        ["dir/sub", "eperm"],
        // A file with a slash at the end, or used as a directory
        ["a.txt/", "enotdir"],
        ["a.txt//", "enotdir"],
        ["a.txt/b.txt", "enotdir"],
        // Nothing there
        ["nonexistent", "enoent"],
        ["nonexistent/", "enoent"],
        ["nonexistent/a.txt", "enoent"],
        ["new\u{DCFF}", "enoent"],
        ["ż".repeat(128), "enametoolong"],
        ["/nonexistent", "enoent"],
        ["/nonexistent/", "enoent"],
        [`/${"ż".repeat(128)}`, "enametoolong"],
        // Read-only places
        ["/nonexistent/a.txt", "enoent"],
        ["/$hologram", "erofs"],
        [FILES, "erofs"],
        [DROPS, "erofs"],
        ["/$hologram/nonexistent", "erofs"],
        [`${DROPS}/id_1`, "erofs"],
        [`${DROPS}/id_1/notes.txt`, "erofs"],
        [`${DROPS}/id_1/notes.txt/`, "erofs"],
        [`${DROPS}/id_1/nonexistent`, "erofs"],
        [`${DROPS}/id_1/${"ż".repeat(128)}`, "erofs"],
        [`${DROPS}/id_2/photos/a.png`, "erofs"],
        [`${DROPS}/nonexistent/a.txt`, "enoent"],
      ]) {
        it(`${JSON.stringify(path)} gives ${reason}`, async () => {
          assert.deepStrictEqual(
            await FileSystem.deleteFile(path),
            error(reason),
          );

          assert.deepStrictEqual(await tree(), TREE);
        });
      }
    });

    it("runs in the order of the calls", async () => {
      const write = () => FileSystem.writeFile("new.txt", new Uint8Array([97]));

      assert.deepStrictEqual(
        await Promise.all([
          write(),
          FileSystem.deleteFile("new.txt"),
          FileSystem.deleteFile("new.txt"),
          write(),
        ]),
        [ok(Type.nil()), ok(Type.nil()), error("enoent"), ok(Type.nil())],
      );

      assert.deepStrictEqual(await tree(), {...TREE, "new.txt": "a"});
    });

    it("a file that something else writes to", async () => {
      const root = await navigator.storage.getDirectory();
      const directory = await root.getDirectoryHandle("hologram_files");
      const handle = await directory.getFileHandle("a.txt");

      await handle.createWritable();

      assert.deepStrictEqual(
        await FileSystem.deleteFile("a.txt"),
        error("ebusy"),
      );
    });

    it("before the first write", async () => {
      opfs.files.delete("hologram_files");

      assert.deepStrictEqual(
        await FileSystem.deleteFile("a.txt"),
        error("enoent"),
      );

      assert.isFalse(opfs.files.has("hologram_files"));
    });

    for (const [label, remove] of missingFeatures) {
      it(`without ${label}`, async () => {
        remove();

        for (const [path, reason] of [
          ["a.txt", "enotsup"],
          ["nonexistent", "enotsup"],
          [FILES, "erofs"],
          [".", "eperm"],
        ]) {
          assert.deepStrictEqual(
            await FileSystem.deleteFile(path),
            error(reason),
          );
        }

        assert.deepStrictEqual(await tree(), TREE);
      });
    }
  });

  describe("info()", () => {
    it("doesn't read a file of OPFS", async () => {
      const file = new File(["a"], "a.txt");

      file.slice = () => {
        throw new Error("read");
      };

      opfs.files.get("hologram_files").set("a.txt", file);

      const [status] = Type.tupleToArray(await FileSystem.info("a.txt"));

      assert.deepStrictEqual(status, Type.atom("ok"));
    });

    // The first and the last second the BEAM gives, 1902-01-01 00:00:00 and 9999-12-31 23:59:59
    for (const [lastModified, expected] of [
      [Date.UTC(1901, 11, 20), -2145916800],
      [Date.UTC(1902, 0, 1), -2145916800],
      [Date.UTC(1902, 0, 1, 0, 0, 1), -2145916799],
      [Date.UTC(9999, 11, 31, 23, 59, 59), 253402300799],
      [Date.UTC(10000, 0, 1), 253402300799],
    ]) {
      it(`time of a file modified at ${lastModified}`, async () => {
        opfs.files
          .get("hologram_files")
          .set("dated.txt", new File([""], "dated.txt", {lastModified}));

        const [, info] = Type.tupleToArray(await FileSystem.info("dated.txt"));

        assert.deepStrictEqual(
          Type.tupleToArray(info)[5],
          Type.integer(expected),
        );
      });
    }

    const type = async (path) => {
      const [, info] = Type.tupleToArray(await FileSystem.info(path));

      return Type.tupleGet(info, 2);
    };

    it("file", async () => {
      assert.deepStrictEqual(await type("dir/b.txt"), Type.atom("regular"));
    });

    it("directory", async () => {
      assert.deepStrictEqual(await type("dir/"), Type.atom("directory"));
    });

    for (const [path, mode] of [
      [FILES, 0o40755],
      ["dir", 0o40755],
      ["a.txt", 0o100644],
    ]) {
      it(`${path} can be changed`, async () => {
        const [, info] = Type.tupleToArray(await FileSystem.info(path));

        assert.deepStrictEqual(Type.tupleGet(info, 3), Type.atom("read_write"));
        assert.deepStrictEqual(Type.tupleGet(info, 7), Type.integer(mode));
        assert.deepStrictEqual(Type.tupleGet(info, 12), Type.integer(1000));
        assert.deepStrictEqual(Type.tupleGet(info, 13), Type.integer(1000));
      });
    }

    describe("a file that changes between finding and opening it, where the browser gives an empty File", () => {
      const files = () => opfs.files.get("hologram_files");

      // Calls the function when the first File is asked for, which is then an empty one, as in Chrome and
      // Safari. Gives the number of Files.
      const emptyFirstFile = (change) => {
        const calls = {count: 0};

        wrapFiles((handle) => ({
          ...handle,
          getFile: async () => {
            calls.count += 1;

            if (calls.count > 1) {
              return handle.getFile();
            }

            change();

            return new File([], "a.txt", {lastModified: 1});
          },
        }));

        return calls;
      };

      it("removed", async () => {
        emptyFirstFile(() => files().delete("a.txt"));

        assert.deepStrictEqual(await FileSystem.info("a.txt"), error("enoent"));
      });

      it("replaced with a directory", async () => {
        emptyFirstFile(() => files().set("a.txt", new Map()));

        assert.deepStrictEqual(await type("a.txt"), Type.atom("directory"));
      });

      it("replaced with another file", async () => {
        emptyFirstFile(() =>
          files().set("a.txt", new File(["new"], "", {lastModified: 5000})),
        );

        const [, info] = Type.tupleToArray(await FileSystem.info("a.txt"));

        assert.deepStrictEqual(Type.tupleGet(info, 1), Type.integer(3));
        assert.deepStrictEqual(Type.tupleGet(info, 5), Type.integer(5));
      });

      it("looks it up from the working directory of the call's time", async () => {
        emptyFirstFile(() => {
          ERTS.workingDirectory = "/";
        });

        assert.deepStrictEqual(await type("a.txt"), Type.atom("regular"));
      });

      it("looks up an empty file twice, without the lock", async () => {
        const calls = emptyFirstFile(() => files().set("a.txt", ""));

        await navigator.locks.request("hologram_files/A.TXT", async () => {
          const [, info] = Type.tupleToArray(await FileSystem.info("a.txt"));

          assert.deepStrictEqual(Type.tupleGet(info, 1), Type.integer(0));
        });

        assert.equal(calls.count, 2);
      });
    });

    it("looks up a file that isn't empty once", async () => {
      let count = 0;

      wrapFiles((handle) => ({
        ...handle,
        getFile: () => {
          count += 1;

          return handle.getFile();
        },
      }));

      await FileSystem.info("a.txt");

      assert.equal(count, 1);
    });

    describe("times of a folder", () => {
      const EPOCH = [0, 0, 0];

      // Gives the times of the access, the modification and the change, in seconds.
      const times = async (path) => {
        const [status, info] = Type.tupleToArray(await FileSystem.info(path));
        assert.deepStrictEqual(status, Type.atom("ok"));

        return Type.tupleToArray(info).slice(4, 7);
      };

      const timesOf = ({changedAt, modifiedAt}) =>
        [modifiedAt, modifiedAt, changedAt].map((time) =>
          Math.floor(time / 1000),
        );

      // Calls the functions after the reads of an entry with their numbers, before the results are given. Gives
      // the number of reads.
      const afterReads = (changes) => {
        const {get} = FileInfoStore.prototype;
        const calls = {count: 0};

        sinon
          .stub(FileInfoStore.prototype, "get")
          .callsFake(async function (names) {
            calls.count += 1;
            const change = changes[calls.count];
            const entry = await get.call(this, names);
            await change?.();

            return entry;
          });

        return calls;
      };

      const spyOnLocks = () => {
        const requests = [];
        const {locks} = navigator;

        setLocks({
          request: (name, options, callback) => {
            requests.push([name, options]);

            return locks.request(name, options, callback);
          },
        });

        return requests;
      };

      for (const [label, path, names] of [
        ["a folder", "dir", ["dir"]],
        ["a path with a slash at the end", "dir/", ["dir"]],
        ["a folder in another one", "dir/sub", ["dir", "sub"]],
        ["a path that goes through a folder", "dir/sub/..", ["dir"]],
        ["the folder of the app's files", FILES, []],
        ["the working directory", ".", []],
      ]) {
        it(`${label}, with an entry`, async () => {
          await putEntry(names, ENTRY_1);
          const requests = spyOnLocks();

          assert.deepStrictEqual(await times(path), timesOf(ENTRY_1));
          assert.deepStrictEqual(requests, []);
        });

        it(`${label}, without an entry`, async () => {
          await putEntry(["other"], ENTRY_1);

          assert.deepStrictEqual(await times(path), EPOCH);
        });
      }

      it("an entry that lacks a time", async () => {
        await putEntry(["dir"], {modifiedAt: 5000});

        assert.deepStrictEqual(await times("dir"), [5, 5, 0]);
      });

      it("starts at the working directory of the call's time", async () => {
        await putEntry(["dir", "sub"], ENTRY_1);

        ERTS.workingDirectory = `${FILES}/dir`;
        const result = times("sub");
        ERTS.workingDirectory = "/";

        assert.deepStrictEqual(await result, timesOf(ENTRY_1));
      });

      it("a file ignores an entry that was left", async () => {
        opfs.files
          .get("hologram_files")
          .set("dated.txt", new File(["a"], "", {lastModified: 7000}));

        await putEntry(["dated.txt"], ENTRY_1);

        assert.deepStrictEqual(await times("dated.txt"), [7, 7, 7]);
      });

      it("a missing folder whose entry was left", async () => {
        await putEntry(["gone"], ENTRY_1);

        assert.deepStrictEqual(await FileSystem.info("gone"), error("enoent"));
      });

      it("folders outside the app's files have none", async () => {
        putDrops();
        await putEntry([], ENTRY_1);
        await putEntry(["id_2", "photos"], ENTRY_1);
        const calls = afterReads({});

        for (const path of [
          "/",
          "/$hologram",
          DROPS,
          `${DROPS}/id_2`,
          `${DROPS}/id_2/photos`,
        ]) {
          assert.deepStrictEqual(await times(path), EPOCH);
        }

        assert.equal(calls.count, 0);
      });

      describe("that changes while it's read", () => {
        it("its entry", async () => {
          await putEntry(["dir"], ENTRY_1);
          const calls = afterReads({1: () => putEntry(["dir"], ENTRY_2)});
          const requests = spyOnLocks();

          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_2));
          assert.equal(calls.count, 3);

          assert.deepStrictEqual(requests, [
            ["hologram_files/DIR", {mode: "shared"}],
          ]);
        });

        it("its entry, which wasn't there at first", async () => {
          const calls = afterReads({1: () => putEntry(["dir"], ENTRY_2)});

          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_2));
          assert.equal(calls.count, 3);
        });

        it("deleted after the folder was found", async () => {
          await putEntry(["dir"], ENTRY_1);

          afterReads({
            1: async () => {
              opfs.files.get("hologram_files").delete("dir");
              await clearEntry(["dir"]);
            },
          });

          assert.deepStrictEqual(await FileSystem.info("dir"), error("enoent"));
        });

        it("deleted before its entry is read for the first time", async () => {
          const {get} = FileInfoStore.prototype;
          const files = opfs.files.get("hologram_files");

          // The folder is found long before, as nothing in the stand-in takes this long.
          sinon
            .stub(FileInfoStore.prototype, "get")
            .callsFake(async function (names) {
              await new Promise((resolve) => setTimeout(resolve, 10));
              files.delete("dir");

              return get.call(this, names);
            });

          assert.deepStrictEqual(await FileSystem.info("dir"), error("enoent"));
        });

        it("replaced with a file", async () => {
          await putEntry(["dir"], ENTRY_1);

          afterReads({
            1: async () => {
              opfs.files
                .get("hologram_files")
                .set("dir", new File(["a"], "", {lastModified: 7000}));

              await clearEntry(["dir"]);
            },
          });

          assert.deepStrictEqual(await times("dir"), [7, 7, 7]);
        });

        it("waits for a delete that runs", async () => {
          await putEntry(["dir"], ENTRY_1);

          const {promise, resolve: release} = Promise.withResolvers();
          let otherTab;

          afterReads({
            1: async () => {
              await clearEntry(["dir"]);

              otherTab = navigator.locks.request(
                "hologram_files/DIR",
                async () => {
                  await promise;
                  opfs.files.get("hologram_files").delete("dir");
                },
              );
            },
          });

          const result = FileSystem.info("dir");

          // Time for the locked read to get to the folder, if it doesn't wait.
          await new Promise((resolve) => setTimeout(resolve, 20));
          release();
          await otherTab;

          assert.deepStrictEqual(await result, error("enoent"));
        });

        it("without locks", async () => {
          setLocks(undefined);
          await putEntry(["dir"], ENTRY_1);
          afterReads({1: () => putEntry(["dir"], ENTRY_2)});

          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_2));
        });

        it("made again by another tab during the locked read", async () => {
          const files = opfs.files.get("hologram_files");

          // The locks don't keep that tab out. It puts the entry first, so a read of the entry that came before
          // the one of the folder would miss it. The folder is looked up first, and isn't there yet.
          afterReads({
            1: () => files.delete("dir"),
            3: async () => {
              await putEntry(["dir"], ENTRY_2);
              files.set("dir", new Map());
            },
          });

          assert.deepStrictEqual(await FileSystem.info("dir"), error("enoent"));
        });

        it("deleted after the browser dropped the locks", async () => {
          opfs = installOpfs({droppableLocks: true});
          const files = new Map([["dir", new Map()]]);
          opfs.files.set("hologram_files", files);

          const calls = afterReads({
            3: async () => {
              opfs.dropLocks();
              files.delete("dir");

              // Time for the loss to be noticed.
              await new Promise((resolve) => setTimeout(resolve));
            },
          });

          assert.deepStrictEqual(await FileSystem.info("dir"), error("enoent"));
          assert.equal(calls.count, 3);
        });
      });

      for (const [label, path, names] of [
        ["a folder", "dir", ["dir"]],
        ["the folder of the app's files, which has no lock", FILES, []],
      ]) {
        for (const number of [1, 2]) {
          it(`${label}, when the page is put away for the Back button during read ${number}`, async () => {
            await putEntry(names, ENTRY_1);

            const {get} = FileInfoStore.prototype;
            let count = 0;

            sinon.stub(FileInfoStore.prototype, "get").callsFake(function (
              ...args
            ) {
              count += 1;
              const entry = get.apply(this, args);

              if (count === number) {
                leaveAndReturn();
              }

              return entry;
            });

            assert.deepStrictEqual(await times(path), timesOf(ENTRY_1));
            assert.equal(count, 3);
          });
        }
      }

      describe("without the database", () => {
        it("no IndexedDB", async () => {
          setGlobal("indexedDB", undefined);

          assert.deepStrictEqual(await times("dir"), EPOCH);
          assert.deepStrictEqual(await times(FILES), EPOCH);
        });

        it("a file doesn't wait for it", async () => {
          sinon.stub(FileInfoStore, "open").returns(new Promise(() => {}));

          const [status] = Type.tupleToArray(await FileSystem.info("a.txt"));

          assert.deepStrictEqual(status, Type.atom("ok"));
        });

        it("a read that fails", async () => {
          await putEntry(["dir"], ENTRY_1);

          sinon.stub(FDBObjectStore.prototype, "get").callsFake(() => {
            throw new DOMException("", "UnknownError");
          });

          assert.deepStrictEqual(await times("dir"), EPOCH);
        });

        it("deleted while it's open", async () => {
          await putEntry(["dir"], ENTRY_1);
          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_1));

          await deleteDatabase();
          assert.deepStrictEqual(await times("dir"), EPOCH);

          await putEntry(["dir"], ENTRY_2);
          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_2));
        });

        it("deleted between opening it and the read", async () => {
          await putEntry(["dir"], ENTRY_1);

          // The connection that the first read gets is closed already.
          const closed = await FileInfoStore.open();
          await deleteDatabase();
          await putEntry(["dir"], ENTRY_2);

          const open = sinon.stub(FileInfoStore, "open");
          open.onFirstCall().resolves(closed);
          open.callThrough();

          // Without locks, so the first read got the entry too.
          const requests = spyOnLocks();

          assert.deepStrictEqual(await times("dir"), timesOf(ENTRY_2));
          assert.deepStrictEqual(requests, []);
        });
      });
    });
  });

  describe("listDirectory()", () => {
    it("directory", async () => {
      const result = await FileSystem.listDirectory("dir");

      assert.deepStrictEqual(
        result,
        ok(Type.list([Type.charlist("b.txt"), Type.charlist("sub")])),
      );
    });

    it("root directory", async () => {
      const result = await FileSystem.listDirectory("/");

      assert.deepStrictEqual(result, ok(charlists(["$hologram"])));
    });

    it("directory of the app's files", async () => {
      const result = await FileSystem.listDirectory(FILES);

      assert.deepStrictEqual(result, ok(charlists(["a.txt", "dir"])));
    });

    it("file", async () => {
      const result = await FileSystem.listDirectory("a.txt");

      assert.deepStrictEqual(result, error("enotdir"));
    });
  });

  describe("locks", () => {
    const files = () => opfs.files.get("hologram_files");
    const inThisTab = (call) => call();

    const tabs = [
      ["in one tab", inThisTab],
      ["in two tabs", callFromAnotherTab],
    ];

    const write = (path, text = "new") =>
      FileSystem.writeFile(path, new TextEncoder().encode(text));

    // Time for the operations to get as far as they can.
    const settle = () => new Promise((resolve) => setTimeout(resolve, 10));

    const holdCommits = () => {
      const entries = files();

      opfs = installOpfs({holdCommits: true});
      opfs.files.set("hologram_files", entries);
    };

    const heldNames = () => opfs.heldCommits.map(({name}) => name).sort();

    const commitAll = () =>
      opfs.heldCommits.splice(0).forEach((commit) => commit.succeed());

    // Gives the requests for locks that are made from now on, as names and modes.
    const spyOnLocks = () => {
      const {locks} = navigator;
      const requests = [];

      setLocks({
        request: (name, options, callback) => {
          requests.push([name, options.mode]);

          return locks.request(name, options, callback);
        },
      });

      return requests;
    };

    for (const [label, paths] of [
      ["in the app's folder", ["new.txt", "other.txt"]],
      ["in one folder", ["dir/new.txt", "dir/other.txt"]],
      ["in two folders", ["dir/new.txt", "dir/sub/other.txt"]],
    ]) {
      it(`writes two files ${label} at the same time`, async () => {
        holdCommits();

        const results = paths.map((path) => write(path));
        await settle();

        assert.deepStrictEqual(heldNames(), ["new.txt", "other.txt"]);

        commitAll();

        assert.deepStrictEqual(await Promise.all(results), [
          ok(Type.nil()),
          ok(Type.nil()),
        ]);
      });
    }

    it("a write doesn't wait for another tab that changes another file", async () => {
      const {promise, resolve: release} = Promise.withResolvers();

      const otherTab = navigator.locks.request(
        "hologram_files/OTHER.TXT",
        () => promise,
      );

      assert.deepStrictEqual(await write("new.txt"), ok(Type.nil()));

      release();
      await otherTab;
    });

    for (const [label, callSecond] of tabs) {
      it(`deleting a folder waits for a write inside it, ${label}`, async () => {
        files().set("empty", new Map());
        holdCommits();

        const writing = write("empty/new.txt");
        await settle();

        let isDeletingDone = false;

        const deleting = callSecond(() =>
          FileSystem.deleteDirectory("empty"),
        ).finally(() => {
          isDeletingDone = true;
        });

        await settle();

        assert.isFalse(isDeletingDone);

        commitAll();

        assert.deepStrictEqual(await writing, ok(Type.nil()));
        assert.deepStrictEqual(await deleting, error("eexist"));
      });

      it(`a write waits for deleting the folder it's in, ${label}`, async () => {
        files().set("empty", new Map());
        holdCommits();

        const {promise, resolve: release} = Promise.withResolvers();
        const {storage} = navigator;

        setStorage({
          getDirectory: async () => {
            const root = await storage.getDirectory();
            const directory = await root.getDirectoryHandle("hologram_files");

            const removeEntry = async (name) => {
              await promise;

              return directory.removeEntry(name);
            };

            return {
              getDirectoryHandle: async () => ({...directory, removeEntry}),
            };
          },
        });

        const deleting = FileSystem.deleteDirectory("empty");
        await settle();

        const writing = callSecond(() => write("empty/new.txt"));
        await settle();

        assert.deepStrictEqual(heldNames(), []);

        release();

        assert.deepStrictEqual(await deleting, ok(Type.nil()));
        assert.deepStrictEqual(await writing, error("enoent"));
      });

      it(`making a folder that is there doesn't wait for a write inside it, ${label}`, async () => {
        holdCommits();

        const writing = write("dir/new.txt");
        await settle();

        assert.deepStrictEqual(
          await callSecond(() => FileSystem.makeDirectory("dir")),
          error("eexist"),
        );

        commitAll();
        await writing;
      });

      it(`a write waits for one of the same name in another case, ${label}`, async () => {
        holdCommits();

        const first = write("a.txt");
        await settle();

        const second = callSecond(() => write("A.txt"));
        await settle();

        assert.deepStrictEqual(heldNames(), ["a.txt"]);

        commitAll();
        await first;
        await settle();

        assert.deepStrictEqual(heldNames(), ["A.txt"]);

        commitAll();
        await second;
      });
    }

    it("making a folder that is there, called while a write inside it runs, doesn't hold up a later write", async () => {
      holdCommits();

      const first = write("dir/new.txt");
      await settle();

      const making = FileSystem.makeDirectory("dir");
      const second = write("dir/other.txt");
      await settle();

      assert.deepStrictEqual(heldNames(), ["new.txt", "other.txt"]);

      commitAll();
      await Promise.all([first, making, second]);
    });

    for (const path of ["new/new.txt", "new/../new.txt"]) {
      it(`a write of ${path} right after making the folder works`, async () => {
        assert.deepStrictEqual(
          await Promise.all([FileSystem.makeDirectory("new"), write(path)]),
          [ok(Type.nil()), ok(Type.nil())],
        );
      });
    }

    it("a read of an empty file doesn't wait for a write of another one", async () => {
      files().set("empty.txt", "");
      holdCommits();

      const writing = write("new.txt");
      await settle();

      assert.deepStrictEqual(
        await FileSystem.readFile("empty.txt"),
        ok(Bitstring.fromBytes(new Uint8Array())),
      );

      commitAll();
      await writing;
    });

    it("a read that needs the locks shares the folders above the file", async () => {
      files().get("dir").get("sub").set("c.txt", "");

      const requests = spyOnLocks();
      await FileSystem.readFile("dir/sub/c.txt");

      assert.deepStrictEqual(requests, [
        ["hologram_files/DIR", "shared"],
        ["hologram_files/DIR/SUB", "shared"],
        ["hologram_files/DIR/SUB/C.TXT", "shared"],
      ]);
    });

    it("making a folder shares it, and has a lock of its own", async () => {
      const requests = spyOnLocks();
      await FileSystem.makeDirectory("dir/new");

      assert.deepStrictEqual(requests, [
        ["hologram_files/DIR", "shared"],
        ["hologram_files/DIR/NEW", "shared"],
        ["hologram_files/DIR/NEW/", "exclusive"],
      ]);
    });

    const A = ["hologram_files/A.TXT", "exclusive"];
    const B = ["hologram_files/DIR/B.TXT", "exclusive"];
    const DIR = ["hologram_files/DIR", "shared"];
    const SUB = ["hologram_files/DIR/SUB", "shared"];

    for (const [path, workingDirectory, expected] of [
      ["a.txt", FILES, [A]],
      ["./a.txt", FILES, [A]],
      [".//a.txt", FILES, [A]],
      [`//$hologram/../$hologram/./files/a.txt`, "/", [A]],
      [`/../..${FILES}/a.txt`, FILES, [A]],
      ["../files/a.txt", FILES, [A]],
      ["dir/../a.txt", FILES, [A, DIR]],
      ["dir/sub/../../a.txt", FILES, [A, DIR, SUB]],
      ["../a.txt", `${FILES}/dir`, [A, DIR]],
      ["dir//b.txt", FILES, [DIR, B]],
      ["b.txt", `${FILES}/dir`, [DIR, B]],
      ["files/dir/b.txt", "/$hologram", [DIR, B]],
    ]) {
      it(`a write of ${path} in ${workingDirectory} takes the locks of the file it leads to`, async () => {
        ERTS.workingDirectory = workingDirectory;

        const requests = spyOnLocks();

        assert.deepStrictEqual(await write(path), ok(Type.nil()));
        assert.deepStrictEqual(requests, expected);
      });
    }

    it("a write of new/.. right after making the folder gives eisdir", async () => {
      assert.deepStrictEqual(
        await Promise.all([FileSystem.makeDirectory("new"), write("new/..")]),
        [ok(Type.nil()), error("eisdir")],
      );
    });

    for (const [path, writeReason, makeReason, deleteReason, expected = []] of [
      ["/", "eisdir", "eexist", "ebusy"],
      ["/new", "eacces", "eacces", "enoent"],
      ["/$hologram", "eisdir", "eexist", "erofs"],
      ["/$hologram/new", "erofs", "erofs", "erofs"],
      [FILES, "eisdir", "eexist", "erofs"],
      [".", "eisdir", "eexist", "einval"],
      ["dir/..", "eisdir", "eexist", "einval", [DIR, DIR, DIR]],
      ["dir/../../new", "erofs", "erofs", "erofs", [DIR, DIR, DIR]],
      [`${DROPS}/new`, "erofs", "erofs", "erofs"],
    ]) {
      it(`a change of ${path} asks for ${expected.length > 0 ? "the locks of the folders it goes through" : "no lock"}`, async () => {
        const requests = spyOnLocks();

        assert.deepStrictEqual(
          [
            await write(path),
            await FileSystem.makeDirectory(path),
            await FileSystem.deleteDirectory(path),
          ],
          [writeReason, makeReason, deleteReason].map((reason) =>
            error(reason),
          ),
        );

        assert.deepStrictEqual(requests, expected);
        assert.deepStrictEqual(await tree(), TREE);
      });
    }
  });

  describe("makeDirectory()", () => {
    for (const path of [
      "new",
      "new/",
      "new//",
      `${FILES}/new`,
      "dir/sub/../../new",
    ]) {
      it(`makes ${path}`, async () => {
        assert.deepStrictEqual(
          await FileSystem.makeDirectory(path),
          ok(Type.nil()),
        );

        assert.deepStrictEqual(await tree(), {...TREE, new: {}});
      });
    }

    it("makes a directory in another one", async () => {
      assert.deepStrictEqual(
        await FileSystem.makeDirectory("dir/new"),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {
        ...TREE,
        dir: {...TREE.dir, new: {}},
      });
    });

    it("makes one with the longest name", async () => {
      const name = `${"ż".repeat(127)}a`;

      assert.deepStrictEqual(
        await FileSystem.makeDirectory(name),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {...TREE, [name]: {}});
    });

    it("makes the directory of the app's files", async () => {
      opfs.files.delete("hologram_files");

      assert.deepStrictEqual(
        await FileSystem.makeDirectory("new"),
        ok(Type.nil()),
      );

      assert.deepStrictEqual(await tree(), {new: {}});
    });

    for (const path of [FILES, "nonexistent/new", "/new", "."]) {
      it(`${path} doesn't make the directory of the app's files`, async () => {
        opfs.files.delete("hologram_files");

        await FileSystem.makeDirectory(path);

        assert.isFalse(opfs.files.has("hologram_files"));
      });
    }

    describe("errors", () => {
      beforeEach(putDrops);

      for (const [path, reason] of [
        // A path that leads to a directory but doesn't name it
        ["/", "eexist"],
        [".", "eexist"],
        ["..", "eexist"],
        ["dir/.", "eexist"],
        ["dir/..", "eexist"],
        ["a.txt/.", "enotdir"],
        ["nonexistent/.", "enoent"],
        // Something there
        ["a.txt", "eexist"],
        ["a.txt/", "eexist"],
        ["dir", "eexist"],
        ["dir/", "eexist"],
        // No directory to make it in
        ["a.txt/new", "enotdir"],
        ["nonexistent/new", "enoent"],
        // Names that can't be used
        ["new\u{DCFF}", "einval"],
        ["new\\dir", "einval"],
        ["ż".repeat(128), "enametoolong"],
        // Something there, in a read-only place
        ["/$hologram", "eexist"],
        [FILES, "eexist"],
        [`${FILES}/`, "eexist"],
        [DROPS, "eexist"],
        [`${DROPS}/id_1`, "eexist"],
        [`${DROPS}/id_1/notes.txt`, "eexist"],
        [`${DROPS}/id_2/photos`, "eexist"],
        // Nothing there, in a read-only place
        ["/new", "eacces"],
        ["/new/", "eacces"],
        [`/${"ż".repeat(128)}`, "enametoolong"],
        ["/$hologram/new", "erofs"],
        [`${DROPS}/new`, "erofs"],
        [`${DROPS}/id_1/new`, "erofs"],
        [`${DROPS}/id_2/photos/new`, "erofs"],
        [`${DROPS}/nonexistent/new`, "enoent"],
        [`${DROPS}/id_1/notes.txt/new`, "enotdir"],
      ]) {
        it(`${JSON.stringify(path)} gives ${reason}`, async () => {
          assert.deepStrictEqual(
            await FileSystem.makeDirectory(path),
            error(reason),
          );

          assert.deepStrictEqual(await tree(), TREE);
        });
      }
    });

    it("runs in the order of the calls", async () => {
      assert.deepStrictEqual(
        await Promise.all([
          FileSystem.makeDirectory("new"),
          FileSystem.makeDirectory("new"),
          FileSystem.makeDirectory("new/sub"),
          FileSystem.writeFile("new/sub/d.txt", new Uint8Array([100])),
        ]),
        [ok(Type.nil()), error("eexist"), ok(Type.nil()), ok(Type.nil())],
      );

      assert.deepStrictEqual(await tree(), {
        ...TREE,
        new: {sub: {"d.txt": "d"}},
      });
    });

    for (const [label, remove] of missingFeatures) {
      it(`without ${label}`, async () => {
        remove();

        for (const [path, reason] of [
          ["new", "enotsup"],
          ["dir/new", "enotsup"],
          [FILES, "eexist"],
          ["/new", "eacces"],
        ]) {
          assert.deepStrictEqual(
            await FileSystem.makeDirectory(path),
            error(reason),
          );
        }

        assert.deepStrictEqual(await tree(), TREE);
      });
    }
  });

  describe("readFile()", () => {
    const content = (text) =>
      ok(Bitstring.fromBytes(new TextEncoder().encode(text)));

    const files = () => opfs.files.get("hologram_files");

    const put = (text, lastModified) =>
      files().set("a.txt", new File([text], "a.txt", {lastModified}));

    // Calls the function once, before or after the first read of a file, and gives the number of reads.
    const aroundFirstRead = (moment, change) => {
      const reads = {count: 0};

      wrapFiles((handle) => ({
        ...handle,
        getFile: async () => {
          const file = await handle.getFile();
          const read = file.arrayBuffer;

          file.arrayBuffer = async () => {
            reads.count += 1;

            const isFirst = reads.count === 1;

            if (isFirst && moment === "before") {
              await change();
            }

            const buffer = await read();

            if (isFirst && moment === "after") {
              await change();
            }

            return buffer;
          };

          return file;
        },
      }));

      return reads;
    };

    const spyOnLocks = () => {
      const original = Object.getOwnPropertyDescriptor(navigator, "locks");
      const {locks} = navigator;
      const requests = [];

      Object.defineProperty(navigator, "locks", {
        configurable: true,
        value: {
          request: (name, options, operation) => {
            requests.push([name, options]);

            return locks.request(name, options, operation);
          },
        },
      });

      restoreLocks = () =>
        original
          ? Object.defineProperty(navigator, "locks", original)
          : delete navigator.locks;

      return requests;
    };

    let restoreLocks;

    beforeEach(() => {
      restoreLocks = () => {};
      put("old", 1000);
    });

    afterEach(() => restoreLocks());

    it("reads an undisturbed file once, without the lock", async () => {
      const requests = spyOnLocks();
      const reads = aroundFirstRead("before", () => {});

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        content("old"),
      );

      assert.equal(reads.count, 1);
      assert.deepStrictEqual(requests, []);
    });

    it("an undisturbed file doesn't wait for a change of it that hasn't replaced it yet", async () => {
      const {promise, resolve: release} = Promise.withResolvers();
      const otherTab = navigator.locks.request(
        "hologram_files/A.TXT",
        () => promise,
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        content("old"),
      );

      release();
      await otherTab;
    });

    for (const [browser, opts] of [
      ["Chrome", {}],
      ["Safari", {readReplacedFiles: true}],
    ]) {
      describe(`a file that changes during the read, as in ${browser}`, () => {
        beforeEach(() => {
          opfs = installOpfs(opts);
          opfs.files.set("hologram_files", new Map());
          put("old", 1000);
        });

        for (const moment of ["before", "after"]) {
          for (const [label, text, lastModified] of [
            ["a longer one", "longer", 2000],
            ["a shorter one", "n", 2000],
            ["one of the same size", "new", 2000],
            ["a longer one of the same time", "longer", 1000],
            ["an empty one", "", 2000],
          ]) {
            it(`replaced with ${label}, ${moment} its content is read`, async () => {
              const requests = spyOnLocks();

              const reads = aroundFirstRead(moment, () =>
                put(text, lastModified),
              );

              assert.deepStrictEqual(
                await FileSystem.readFile("a.txt"),
                content(text),
              );

              assert.equal(reads.count, 2);

              assert.deepStrictEqual(requests, [
                ["hologram_files/A.TXT", {mode: "shared"}],
              ]);
            });
          }

          it(`removed, ${moment} its content is read`, async () => {
            aroundFirstRead(moment, () => files().delete("a.txt"));

            assert.deepStrictEqual(
              await FileSystem.readFile("a.txt"),
              error("enoent"),
            );
          });

          it(`replaced with a directory, ${moment} its content is read`, async () => {
            aroundFirstRead(moment, () => files().set("a.txt", new Map()));

            assert.deepStrictEqual(
              await FileSystem.readFile("a.txt"),
              error("eisdir"),
            );
          });
        }
      });
    }

    describe("a file that could change without a trace", () => {
      const NOW = Date.UTC(2026, 0, 1, 12, 0, 0);

      let originalNow;

      beforeEach(() => {
        originalNow = Date.now;
        Date.now = () => NOW;
      });

      afterEach(() => {
        Date.now = originalNow;
      });

      for (const [label, text, lastModified, isLocked] of [
        ["a whole second, now", "old", NOW, true],
        ["a whole second, 1 second ago", "old", NOW - 1000, true],
        ["a whole second, 2 seconds ago", "old", NOW - 2000, false],
        ["a whole second, in the future", "old", NOW + 1000, true],
        ["milliseconds, 1 ago", "old", NOW - 1, false],
        ["an empty file", "", 1, true],
      ]) {
        it(`${label}, is read once, ${isLocked ? "with" : "without"} the lock`, async () => {
          put(text, lastModified);

          const requests = spyOnLocks();
          const reads = aroundFirstRead("before", () => {});

          assert.deepStrictEqual(
            await FileSystem.readFile("a.txt"),
            content(text),
          );

          assert.equal(reads.count, 1);

          assert.deepStrictEqual(
            requests,
            isLocked ? [["hologram_files/A.TXT", {mode: "shared"}]] : [],
          );
        });
      }

      it("waits for the changes of one second in Safari", async () => {
        opfs = installOpfs({readReplacedFiles: true});
        opfs.files.set("hologram_files", new Map());
        put("old", NOW);

        const {promise, resolve: release} = Promise.withResolvers();

        const otherTab = navigator.locks.request(
          "hologram_files/A.TXT",
          async () => {
            await promise;
            put("longer", NOW);
            await new Promise((resolve) => setTimeout(resolve, 5));
            put("new", NOW);
          },
        );

        const result = FileSystem.readFile("a.txt");

        await new Promise((resolve) => setTimeout(resolve, 5));
        release();
        await otherTab;

        assert.deepStrictEqual(await result, content("new"));
      });
    });

    describe("a new file whose first write isn't done", () => {
      let write, result;

      beforeEach(async () => {
        opfs = installOpfs({holdCommits: true});

        write = FileSystem.writeFile(
          "new.txt",
          new TextEncoder().encode("new"),
        );

        while (opfs.heldCommits.length === 0) {
          await new Promise((resolve) => setTimeout(resolve));
        }

        result = FileSystem.readFile("new.txt");

        // Time for the read to get to the empty file, if it doesn't wait.
        await new Promise((resolve) => setTimeout(resolve, 10));
      });

      it("gives its content when the write works", async () => {
        opfs.heldCommits.shift().succeed();
        await write;

        assert.deepStrictEqual(await result, content("new"));
      });

      it("isn't there when the write fails", async () => {
        opfs.heldCommits.shift().fail();
        await write.catch(() => {});

        assert.deepStrictEqual(await result, error("enoent"));
      });
    });

    it("removed between finding and opening it", async () => {
      wrapFiles((handle) => ({
        ...handle,
        getFile: () => {
          files().delete("a.txt");

          return handle.getFile();
        },
      }));

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        error("enoent"),
      );
    });

    it("removed between finding and opening it, where the browser gives an empty File, as Safari does", async () => {
      wrapFiles((handle) => ({
        ...handle,
        getFile: async () => {
          files().delete("a.txt");

          return new File([], "a.txt", {lastModified: 1});
        },
      }));

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        error("enoent"),
      );
    });

    it("the second read waits for a change that runs", async () => {
      const {promise, resolve: release} = Promise.withResolvers();
      let otherTab;

      aroundFirstRead("before", () => {
        put("half", 2000);

        otherTab = navigator.locks.request("hologram_files/A.TXT", async () => {
          await promise;
          put("whole", 3000);
        });
      });

      const result = FileSystem.readFile("a.txt");

      // Time for the second read to get to the file, if it doesn't wait.
      await new Promise((resolve) => setTimeout(resolve, 10));
      release();
      await otherTab;

      assert.deepStrictEqual(await result, content("whole"));
    });

    it("the second read starts at the working directory of the call's time", async () => {
      aroundFirstRead("before", () => {
        ERTS.workingDirectory = "/";
        put("new", 2000);
      });

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        content("new"),
      );
    });

    it("the second read works without locks", async () => {
      spyOnLocks();

      Object.defineProperty(navigator, "locks", {
        configurable: true,
        value: undefined,
      });

      aroundFirstRead("before", () => put("new", 2000));

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        content("new"),
      );
    });

    it("gives the error of a file that can't be read at all", async () => {
      wrapFiles((handle) => ({
        ...handle,
        getFile: () => Promise.reject(new DOMException("", "NotAllowedError")),
      }));

      assert.deepStrictEqual(
        await FileSystem.readFile("a.txt"),
        error("eacces"),
      );
    });

    it("throws an error that isn't the browser's, without a second read", async () => {
      const bug = new TypeError("my bug");

      const reads = aroundFirstRead("before", () => {
        throw bug;
      });

      let thrown;

      try {
        await FileSystem.readFile("a.txt");
      } catch (error) {
        thrown = error;
      }

      assert.equal(thrown, bug);
      assert.equal(reads.count, 1);
    });
  });

  describe("setWorkingDirectory()", () => {
    it("removes the parts that lead nowhere from the path", async () => {
      const result = await FileSystem.setWorkingDirectory("dir//./sub/../sub/");

      assert.deepStrictEqual(result, ok(Type.charlist(`${FILES}/dir/sub`)));
      assert.equal(ERTS.workingDirectory, `${FILES}/dir/sub`);
    });

    it("directories above the app's files", async () => {
      ERTS.workingDirectory = `${FILES}/dir`;

      await FileSystem.setWorkingDirectory("..");
      assert.equal(ERTS.workingDirectory, FILES);

      await FileSystem.setWorkingDirectory("..");
      assert.equal(ERTS.workingDirectory, "/$hologram");

      await FileSystem.setWorkingDirectory("..");
      assert.equal(ERTS.workingDirectory, "/");
    });

    it("counts the last call, even when an earlier one takes longer", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory(`${FILES}/dir/sub/../sub/../sub`),
        FileSystem.setWorkingDirectory(`${FILES}/dir`),
      ]);

      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);
    });

    it("starts a relative path at the directory the call before set", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory(`${FILES}/dir`),
        FileSystem.setWorkingDirectory("sub"),
      ]);

      assert.equal(ERTS.workingDirectory, `${FILES}/dir/sub`);
    });

    it("works after a call that threw", async () => {
      const {storage} = navigator;
      setStorage({getDirectory: () => Promise.reject(new TypeError("my bug"))});
      await FileSystem.setWorkingDirectory(`${FILES}/dir`).catch(() => {});
      setStorage(storage);

      await FileSystem.setWorkingDirectory(`${FILES}/dir`);

      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);
    });

    it("keeps the old one after an error", async () => {
      ERTS.workingDirectory = `${FILES}/dir`;

      const result = await FileSystem.setWorkingDirectory("b.txt");

      assert.deepStrictEqual(result, error("enotdir"));
      assert.equal(ERTS.workingDirectory, `${FILES}/dir`);
    });

    it("calls the hook with the new path before each change, and not after an error", async () => {
      const calls = [];

      ERTS.workingDirectoryChangeHook = (path) =>
        calls.push([path, ERTS.workingDirectory]);

      await FileSystem.setWorkingDirectory("dir/./sub/");
      await FileSystem.setWorkingDirectory("missing");
      await FileSystem.setWorkingDirectory("c.txt");
      await FileSystem.setWorkingDirectory("..");

      assert.deepStrictEqual(calls, [
        [`${FILES}/dir/sub`, FILES],
        [`${FILES}/dir`, `${FILES}/dir/sub`],
      ]);
    });

    it("keeps the old one when the hook raises", async () => {
      ERTS.workingDirectoryChangeHook = () => {
        throw new Error("my_error");
      };

      let raised = null;

      try {
        await FileSystem.setWorkingDirectory("dir");
      } catch (error) {
        raised = error;
      }

      assert.equal(raised?.message, "my_error");
      assert.equal(ERTS.workingDirectory, FILES);
    });
  });

  describe("the stored times of folders", () => {
    const NOW = Date.UTC(2026, 10, 11, 12, 13, 14, 555);
    const NEW_ENTRY = {changedAt: NOW, modifiedAt: NOW};

    const write = (path, text, opts) =>
      FileSystem.writeFile(path, new TextEncoder().encode(text), opts);

    // Makes each put fail as on a full disk, where the browser aborts the transaction.
    const fillDisk = () => {
      const {put} = FDBObjectStore.prototype;

      return sinon.stub(FDBObjectStore.prototype, "put").callsFake(function (
        ...args
      ) {
        const request = put.apply(this, args);
        this.transaction._abort("QuotaExceededError");

        return request;
      });
    };

    // Each with a label, the change, and the contents of the app's files after it.
    const changes = [
      [
        "making a file",
        () => write("dir/new.txt", "new"),
        {...TREE, dir: {...TREE.dir, "new.txt": "new"}},
      ],
      [
        "making a directory",
        () => FileSystem.makeDirectory("dir/new"),
        {...TREE, dir: {...TREE.dir, new: {}}},
      ],
      [
        "deleting a file",
        () => FileSystem.deleteFile("dir/b.txt"),
        {...TREE, dir: {sub: TREE.dir.sub}},
      ],
      [
        "deleting a directory",
        async () => {
          opfs.files.get("hologram_files").get("dir").get("sub").clear();

          return FileSystem.deleteDirectory("dir/sub");
        },
        {...TREE, dir: {"b.txt": "bb"}},
      ],
    ];

    beforeEach(async () => {
      for (const names of [[], ["dir"], ["dir", "sub"]]) {
        await putEntry(names, ENTRY_1);
      }

      sinon.stub(Date, "now").returns(NOW);
    });

    for (const [label, change] of changes) {
      it(`${label} sets the ones of the folder it's in only`, async () => {
        assert.deepStrictEqual(await change(), ok(Type.nil()));

        assert.deepStrictEqual(await getEntry(["dir"]), NEW_ENTRY);
        assert.deepStrictEqual(await getEntry([]), ENTRY_1);
      });
    }

    for (const [label, change] of [
      ["making a file", () => write("new.txt", "new")],
      ["making a directory", () => FileSystem.makeDirectory("new")],
      ["deleting a file", () => FileSystem.deleteFile("a.txt")],
      ["a path that goes through a folder", () => write("dir/../b.txt", "")],
    ]) {
      it(`${label} sets the ones of the app's folder`, async () => {
        assert.deepStrictEqual(await change(), ok(Type.nil()));

        assert.deepStrictEqual(await getEntry([]), NEW_ENTRY);
        assert.deepStrictEqual(await getEntry(["dir"]), ENTRY_1);
      });
    }

    it("the first write sets the ones of the app's folder", async () => {
      opfs.files.delete("hologram_files");

      assert.deepStrictEqual(await write("new.txt", "new"), ok(Type.nil()));
      assert.deepStrictEqual(await getEntry([]), NEW_ENTRY);
    });

    it("a new folder has them", async () => {
      await FileSystem.makeDirectory("dir/new");

      assert.deepStrictEqual(await getEntry(["dir", "new"]), NEW_ENTRY);

      const [, info] = Type.tupleToArray(await FileSystem.info("dir/new"));
      const seconds = Type.integer(Math.floor(NOW / 1000));

      assert.deepStrictEqual(Type.tupleToArray(info).slice(4, 7), [
        seconds,
        seconds,
        seconds,
      ]);
    });

    it("the other fields of the folder stay", async () => {
      await putEntry(["dir"], {...ENTRY_1, other: 1});
      await write("dir/new.txt", "new");

      assert.deepStrictEqual(await getEntry(["dir"]), {...NEW_ENTRY, other: 1});
    });

    for (const [label, change, result] of [
      ["replacing a file", () => write("dir/b.txt", "new"), ok(Type.nil())],
      [
        "an append",
        () => write("dir/b.txt", "new", {append: true}),
        ok(Type.nil()),
      ],
      [
        "an exclusive write of a file that is there",
        () => write("dir/b.txt", "new", {exclusive: true}),
        error("eexist"),
      ],
      [
        "making a directory that is there",
        () => FileSystem.makeDirectory("dir/sub"),
        error("eexist"),
      ],
      [
        "deleting a directory with entries",
        () => FileSystem.deleteDirectory("dir/sub"),
        error("eexist"),
      ],
      [
        "deleting a missing file",
        () => FileSystem.deleteFile("dir/missing"),
        error("enoent"),
      ],
      [
        "a write of a new file that fails",
        () => {
          wrapFiles((handle) => ({
            ...handle,
            createWritable: () =>
              Promise.reject(new DOMException("", "QuotaExceededError")),
          }));

          return write("dir/new.txt", "new");
        },
        error("enospc"),
      ],
    ]) {
      it(`${label} changes none`, async () => {
        assert.deepStrictEqual(await change(), result);

        for (const names of [[], ["dir"], ["dir", "sub"]]) {
          assert.deepStrictEqual(await getEntry(names), ENTRY_1);
        }
      });
    }

    it("replacing a file keeps what is stored about it", async () => {
      await putEntry(["a.txt"], ENTRY_2);
      await write("a.txt", "new");

      assert.deepStrictEqual(await getEntry(["a.txt"]), ENTRY_2);
    });

    describe("of an earlier file or folder", () => {
      beforeEach(async () => {
        opfs.files.get("hologram_files").set("old", new Map());
        await putEntry(["old"], ENTRY_2);
        await putEntry(["old", "a.txt"], ENTRY_2);
      });

      const assertEntries = async (entry) => {
        assert.deepStrictEqual(await getEntry(["old"]), entry);
        assert.isNull(await getEntry(["old", "a.txt"]));
      };

      it("are gone after deleting a folder", async () => {
        await FileSystem.deleteDirectory("old");

        await assertEntries(null);
      });

      it("are gone after deleting a file", async () => {
        opfs.files.get("hologram_files").set("old", "old");
        await FileSystem.deleteFile("old");

        await assertEntries(null);
      });

      for (const [label, make, entry] of [
        ["file", () => write("old", "new"), null],
        ["folder", () => FileSystem.makeDirectory("old"), NEW_ENTRY],
      ]) {
        it(`don't reach a new ${label} when clearing them after the delete failed`, async () => {
          const clear = sinon
            .stub(FileInfoStore.prototype, "clear")
            .rejects(new DOMException("", "UnknownError"));

          assert.deepStrictEqual(
            await FileSystem.deleteDirectory("old"),
            ok(Type.nil()),
          );

          clear.restore();
          assert.deepStrictEqual(await getEntry(["old"]), ENTRY_2);

          assert.deepStrictEqual(await make(), ok(Type.nil()));
          await assertEntries(entry);
        });
      }

      it("don't reach a new folder when the disk is too full for its own", async () => {
        opfs.files.get("hologram_files").delete("old");
        fillDisk();

        assert.deepStrictEqual(
          await FileSystem.makeDirectory("old"),
          ok(Type.nil()),
        );

        await assertEntries(null);
      });
    });

    describe("without the database", () => {
      for (const [label, change, contents] of changes) {
        it(`${label} works without IndexedDB`, async () => {
          await FileInfoStore.reset();
          setGlobal("indexedDB", undefined);

          assert.deepStrictEqual(await change(), ok(Type.nil()));
          assert.deepStrictEqual(await tree(), contents);
        });

        it(`${label} works when the disk is too full for it`, async () => {
          const fullPut = fillDisk();

          assert.deepStrictEqual(await change(), ok(Type.nil()));
          assert.deepStrictEqual(await tree(), contents);
          assert.isTrue(fullPut.called);
          assert.deepStrictEqual(await getEntry(["dir"]), ENTRY_1);
        });

        it(`${label} sets them when the database was deleted after it was opened`, async () => {
          const closed = await FileInfoStore.open();
          await deleteDatabase();

          const open = sinon.stub(FileInfoStore, "open");
          open.onFirstCall().resolves(closed);
          open.callThrough();

          assert.deepStrictEqual(await change(), ok(Type.nil()));
          assert.deepStrictEqual(await tree(), contents);
          assert.deepStrictEqual(await getEntry(["dir"]), NEW_ENTRY);
        });

        it(`${label} works while the browser keeps another tab suspended`, async () => {
          await FileInfoStore.open();

          const db = await new Promise((resolve) => {
            const request = indexedDB.open("hologram_file_info");
            request.onsuccess = () => resolve(request.result);
          });

          const suspended = db.transaction(["entries"], "readwrite");
          const start = suspended._start;

          suspended._start = () => {
            suspended._started = true;
          };

          // The time limit passes at once.
          const setTimeout = sinon
            .stub(globalThis, "setTimeout")
            .callsFake((callback) => setImmediate(callback));

          sinon
            .stub(globalThis, "clearTimeout")
            .callsFake((timer) => clearImmediate(timer));

          assert.deepStrictEqual(await change(), ok(Type.nil()));
          assert.deepStrictEqual(await tree(), contents);
          assert.isTrue(setTimeout.called);
          assert.isNull(await FileInfoStore.open());

          start.call(suspended);
          db.close();
        });
      }

      it("a change that fails on a closed connection is tried only twice", async () => {
        const update = sinon
          .stub(FileInfoStore.prototype, "update")
          .rejects(new DOMException("", "InvalidStateError"));

        assert.deepStrictEqual(
          await write("dir/new.txt", "new"),
          ok(Type.nil()),
        );

        assert.equal(update.callCount, 2);
      });
    });
  });

  describe("writeFile()", () => {
    const bytes = (text) => new TextEncoder().encode(text);

    const write = (path, text = "new", opts) =>
      FileSystem.writeFile(path, bytes(text), opts);

    const assertContent = async (path, text) =>
      assert.deepStrictEqual(
        await FileSystem.readFile(path),
        ok(Bitstring.fromBytes(bytes(text))),
      );

    for (const path of [
      "new.txt",
      `${FILES}/new.txt`,
      "dir/new.txt",
      "//$hologram/./files//dir/sub/../new.txt",
      "zażółć 😀.txt",
      // The longest name, of 255 bytes
      `${"ż".repeat(127)}a`,
    ]) {
      it(`makes ${path}`, async () => {
        assert.deepStrictEqual(await write(path), ok(Type.nil()));
        await assertContent(path, "new");
      });
    }

    it("replaces the content of a file", async () => {
      assert.deepStrictEqual(await write("dir/b.txt", "x"), ok(Type.nil()));

      assert.deepStrictEqual(await tree(), {
        ...TREE,
        dir: {...TREE.dir, "b.txt": "x"},
      });
    });

    it("writes bytes that aren't text", async () => {
      await FileSystem.writeFile("new.bin", new Uint8Array([0, 255, 128, 10]));

      assert.deepStrictEqual(
        await FileSystem.readFile("new.bin"),
        ok(Bitstring.fromBytes(new Uint8Array([0, 255, 128, 10]))),
      );
    });

    it("writes only a part of a buffer in Safari, which ignores the bounds of a part", async () => {
      wrapFiles((handle) => ({
        ...handle,
        createWritable: async (...args) => {
          const writable = await handle.createWritable(...args);

          return {
            ...writable,
            write: ({buffer}) => writable.write(new Uint8Array(buffer)),
          };
        },
      }));

      await FileSystem.writeFile(
        "new.txt",
        bytes("abcd").slice().subarray(1, 3),
      );

      await assertContent("new.txt", "bc");
    });

    it("writes no bytes", async () => {
      assert.deepStrictEqual(await write("new.txt", ""), ok(Type.nil()));
      assert.deepStrictEqual(await write("a.txt", ""), ok(Type.nil()));

      await assertContent("new.txt", "");
      await assertContent("a.txt", "");
    });

    describe("compressed", () => {
      const assertUnzipped = async (path, text) => {
        const result = await FileSystem.readFile(path);
        const content = Bitstring.toBytes(Type.tupleGet(result, 1));

        assert.strictEqual(gunzipSync(content).toString(), text);
      };

      for (const [label, text] of [
        ["text", "new"],
        ["no bytes", ""],
        [
          "compressed content of more than one chunk",
          // Text that gzip can't make much smaller
          Array.from({length: 100_000}, (_item, i) =>
            Math.imul(i, 2_654_435_761).toString(36),
          ).join(""),
        ],
      ]) {
        it(label, async () => {
          assert.deepStrictEqual(
            await write("a.txt", text, {compressed: true}),
            ok(Type.nil()),
          );

          await assertUnzipped("a.txt", text);
        });
      }

      it("no CompressionStream", async () => {
        const original = globalThis.CompressionStream;
        delete globalThis.CompressionStream;

        try {
          for (const path of ["a.txt", "new.txt"]) {
            assert.deepStrictEqual(
              await write(path, "new", {compressed: true}),
              error("enotsup"),
            );
          }
        } finally {
          globalThis.CompressionStream = original;
        }

        assert.deepStrictEqual(await tree(), TREE);
      });

      it("keeps the order of the calls", async () => {
        const results = await Promise.all([
          write("new.txt", "first", {compressed: true}),
          write("new.txt", "second"),
        ]);

        assert.deepStrictEqual(results, [ok(Type.nil()), ok(Type.nil())]);
        await assertContent("new.txt", "second");
      });
    });

    it("makes the directory of the app's files", async () => {
      opfs.files.delete("hologram_files");

      assert.deepStrictEqual(await write("new.txt"), ok(Type.nil()));
      assert.deepStrictEqual(await tree(), {"new.txt": "new"});
    });

    for (const path of ["nonexistent/new.txt", "/new.txt", "new/", "."]) {
      it(`${path} doesn't make the directory of the app's files`, async () => {
        opfs.files.delete("hologram_files");

        await write(path);

        assert.isFalse(opfs.files.has("hologram_files"));
      });
    }

    describe("errors", () => {
      beforeEach(putDrops);

      const failing = [
        // A path that leads to a directory but doesn't name it
        ["/", "eisdir"],
        ["//", "eisdir"],
        ["/.", "eisdir"],
        [".", "eisdir"],
        ["..", "eisdir"],
        ["./", "eisdir"],
        ["dir/.", "eisdir"],
        ["dir/..", "eisdir"],
        ["a.txt/.", "enotdir"],
        ["a.txt/..", "enotdir"],
        ["nonexistent/.", "enoent"],
        ["nonexistent/..", "enoent"],
        // A slash at the end
        ["a.txt/", "eisdir"],
        ["dir/", "eisdir"],
        ["new.txt/", "eisdir"],
        ["new.txt//", "eisdir"],
        // A directory
        ["dir", "eisdir"],
        ["dir/sub", "eisdir"],
        // No directory to write in
        ["a.txt/new.txt", "enotdir"],
        ["a.txt/../new.txt", "enotdir"],
        ["nonexistent/new.txt", "enoent"],
        ["nonexistent/../new.txt", "enoent"],
        ["nonexistent/new.txt/", "enoent"],
        // Names that OPFS doesn't take, the first one with the byte 255, which isn't valid UTF-8
        ["new\u{DCFF}", "einval"],
        ["new\\txt", "einval"],
        ["nonexistent/new\u{DCFF}", "enoent"],
        ["new\u{DCFF}/new.txt", "enoent"],
        // Names that are too long
        ["ż".repeat(128), "enametoolong"],
        [`${"ż".repeat(128)}/`, "eisdir"],
        ["new\u{DCFF}/", "eisdir"],
        [`${"ż".repeat(128)}/.`, "enametoolong"],
        [`${"ż".repeat(128)}/new.txt`, "enametoolong"],
        [`/${"ż".repeat(128)}`, "enametoolong"],
        ["\u{DCFF}".repeat(256), "enametoolong"],
        ["\u{DCFF}".repeat(255), "einval"],
        [`nonexistent/${"ż".repeat(128)}`, "enoent"],
        [`a.txt/${"ż".repeat(128)}`, "enotdir"],
        // Read-only places
        ["/new.txt", "eacces"],
        ["/$hologram/drops/new\u{DCFF}", "einval"],
        [`${DROPS}/${"ż".repeat(128)}`, "enametoolong"],
        ["/$hologram/new.txt", "erofs"],
        [`${DROPS}/new.txt`, "erofs"],
        [`${DROPS}/id_1/notes.txt`, "erofs"],
        [`${DROPS}/id_1/new.txt`, "erofs"],
        [`${DROPS}/id_2/photos/a.png`, "erofs"],
        [`${DROPS}/id_2/photos/new.txt`, "erofs"],
        // A directory in a read-only place
        ["/$hologram", "eisdir"],
        [FILES, "eisdir"],
        [DROPS, "eisdir"],
        [`${DROPS}/id_1`, "eisdir"],
        [`${DROPS}/id_2/photos`, "eisdir"],
        // A slash at the end in a read-only place
        ["/new.txt/", "eisdir"],
        [`/${"ż".repeat(128)}/`, "eisdir"],
        [`${FILES}/`, "eisdir"],
        [`${DROPS}/new.txt/`, "eisdir"],
        [`${DROPS}/id_1/notes.txt/`, "eisdir"],
        ["/nonexistent/new.txt", "enoent"],
        [`${DROPS}/nonexistent/new.txt`, "enoent"],
        [`${DROPS}/id_1/notes.txt/new.txt`, "enotdir"],
      ];

      for (const [path, reason] of failing) {
        it(`${JSON.stringify(path)} gives ${reason}`, async () => {
          assert.deepStrictEqual(await write(path), error(reason));
          assert.deepStrictEqual(await tree(), TREE);
        });
      }
    });

    describe("without", () => {
      for (const [label, remove] of missingFeatures) {
        it(label, async () => {
          remove();

          for (const [path, reason] of [
            ["a.txt", "enotsup"],
            ["new.txt", "enotsup"],
            ["dir/new.txt", "enotsup"],
            [".", "eisdir"],
            ["/new.txt", "eacces"],
            [FILES, "eisdir"],
            [`${DROPS}/new.txt`, "erofs"],
          ]) {
            assert.deepStrictEqual(await write(path), error(reason));
          }

          assert.deepStrictEqual(await tree(), TREE);

          opfs.files.delete("hologram_files");

          assert.deepStrictEqual(await write("new.txt"), error("enotsup"));
          assert.isFalse(opfs.files.has("hologram_files"));
        });
      }
    });

    describe("order", () => {
      it("runs the changes in the order of the calls", async () => {
        // The first path takes longer to walk.
        const results = await Promise.all([
          write("dir/sub/../sub/../../new.txt", "first"),
          write("new.txt", "second"),
        ]);

        assert.deepStrictEqual(results, [ok(Type.nil()), ok(Type.nil())]);
        await assertContent("new.txt", "second");
      });

      it("starts a change only when the one before it of the same file is done", async () => {
        opfs = installOpfs({holdCommits: true});

        const results = [write("new.txt", "first"), write("new.txt", "second")];

        for (const text of ["first", "second"]) {
          while (opfs.heldCommits.length === 0) {
            await new Promise((resolve) => setTimeout(resolve));
          }

          // Time for the other change to get here too, if it doesn't wait.
          await new Promise((resolve) => setTimeout(resolve, 10));
          assert.equal(opfs.heldCommits.length, 1);

          opfs.heldCommits.shift().succeed();
          await results.shift();
          assert.deepStrictEqual(await tree(), {"new.txt": text});
        }
      });

      it("waits for a change of another tab", async () => {
        const {promise, resolve: release} = Promise.withResolvers();

        const otherTab = navigator.locks.request(
          "hologram_files/NEW.TXT",
          () => promise,
        );

        const result = write("new.txt");

        await new Promise((resolve) => setTimeout(resolve, 10));
        assert.deepStrictEqual(await tree(), TREE);

        release();
        await otherTab;

        assert.deepStrictEqual(await result, ok(Type.nil()));
        await assertContent("new.txt", "new");
      });

      it("runs a change after one that failed", async () => {
        const results = await Promise.all([
          write("new.txt/"),
          write("new.txt"),
        ]);

        assert.deepStrictEqual(results, [error("eisdir"), ok(Type.nil())]);
      });
    });

    it("starts a relative path at the working directory of the call's time", async () => {
      ERTS.workingDirectory = `${FILES}/dir`;

      const first = write("new.txt", "first");
      // It's the same file, so this one waits for the first.
      const second = write("../dir/new.txt", "-second", {append: true});

      ERTS.workingDirectory = "/";

      assert.deepStrictEqual(await Promise.all([first, second]), [
        ok(Type.nil()),
        ok(Type.nil()),
      ]);

      await assertContent(`${FILES}/dir/new.txt`, "first-second");
    });

    describe("options", () => {
      beforeEach(() => {
        DroppedFileRegistry.put(
          "id_1",
          droppedFile(new File(["note"], "notes.txt")),
        );
      });

      for (const [label, opts, text, expected] of [
        ["append", {append: true}, "new", "bbnew"],
        ["append no bytes", {append: true}, "", "bb"],
        ["keep, with more bytes", {keep: true}, "new", "new"],
        ["keep, with fewer bytes", {keep: true}, "x", "xb"],
        ["keep, with no bytes", {keep: true}, "", "bb"],
        ["append and keep", {append: true, keep: true}, "x", "bbx"],
      ]) {
        it(`${label}, on a file that is there`, async () => {
          assert.deepStrictEqual(
            await write("dir/b.txt", text, opts),
            ok(Type.nil()),
          );

          await assertContent("dir/b.txt", expected);
        });

        it(`${label}, on a new file`, async () => {
          assert.deepStrictEqual(
            await write("dir/new.txt", text, opts),
            ok(Type.nil()),
          );

          await assertContent("dir/new.txt", text);
        });
      }

      it("append counts bytes, not characters", async () => {
        await write("new.txt", "ż😀");
        await write("new.txt", "ł", {append: true});

        await assertContent("new.txt", "ż😀ł");
      });

      it("appends of the same time are all kept", async () => {
        await Promise.all(
          ["1", "2", "3"].map((text) => write("a.txt", text, {append: true})),
        );

        await assertContent("a.txt", "a123");
      });

      it("append on a directory", async () => {
        assert.deepStrictEqual(
          await write("dir", "new", {append: true}),
          error("eisdir"),
        );
      });

      for (const opts of [
        {exclusive: true},
        {append: true, exclusive: true},
        {exclusive: true, keep: true},
      ]) {
        it(`${Object.keys(opts).join(" and ")}, on a new file`, async () => {
          assert.deepStrictEqual(
            await write("new.txt", "new", opts),
            ok(Type.nil()),
          );

          await assertContent("new.txt", "new");
        });

        for (const [path, reason] of [
          ["a.txt", "eexist"],
          ["dir", "eexist"],
          [".", "eexist"],
          ["dir/..", "eexist"],
          ["/", "eexist"],
          ["a.txt/", "eisdir"],
          ["new.txt/", "eisdir"],
          ["nonexistent/new.txt", "enoent"],
          // What is there counts before the place is read-only.
          [FILES, "eexist"],
          [`${DROPS}/id_1`, "eexist"],
          [`${DROPS}/id_1/notes.txt`, "eexist"],
          [`${DROPS}/id_1/notes.txt/`, "eisdir"],
          [`${DROPS}/id_1/new.txt`, "erofs"],
          ["/new.txt", "eacces"],
        ]) {
          it(`${Object.keys(opts).join(" and ")}, on ${path}`, async () => {
            assert.deepStrictEqual(
              await write(path, "new", opts),
              error(reason),
            );

            assert.deepStrictEqual(await tree(), TREE);
          });
        }
      }

      it("only one of two exclusive writes makes the file", async () => {
        const results = await Promise.all([
          write("new.txt", "first", {exclusive: true}),
          write("new.txt", "second", {exclusive: true}),
        ]);

        assert.deepStrictEqual(results, [ok(Type.nil()), error("eexist")]);
        await assertContent("new.txt", "first");
      });
    });

    describe("a write that fails", () => {
      const fail = (name) => () => Promise.reject(new DOMException("", name));

      // Makes the methods of each writable fail, with the name of an exception for each.
      const failMethods = (names) =>
        wrapFiles((handle) => ({
          ...handle,
          createWritable: async (...args) => {
            const writable = await handle.createWritable(...args);

            const methods = Object.entries(names).map(([method, name]) => [
              method,
              fail(name),
            ]);

            return {...writable, ...Object.fromEntries(methods)};
          },
        }));

      const causes = [
        [
          "no createWritable",
          "enotsup",
          () => wrapFiles(({getFile}) => ({getFile})),
        ],
        [
          "createWritable()",
          "ebusy",
          () =>
            wrapFiles((handle) => ({
              ...handle,
              createWritable: fail("NoModificationAllowedError"),
            })),
        ],
        ["write()", "enospc", () => failMethods({write: "QuotaExceededError"})],
        [
          // Chrome can give it when the quota is exceeded.
          "write() with an AbortError",
          "enospc",
          () => failMethods({write: "AbortError"}),
        ],
        [
          "close() with an AbortError",
          "eio",
          () => failMethods({close: "AbortError"}),
        ],
        ["close()", "enospc", () => failMethods({close: "QuotaExceededError"})],
      ];

      for (const [label, reason, cause] of causes) {
        for (const opts of [
          {},
          {append: true},
          {compressed: true},
          {keep: true},
        ]) {
          const mode = Object.keys(opts)[0] ?? "replace";

          for (const path of ["a.txt", "dir/new.txt"]) {
            it(`${label}, ${mode}, ${path}`, async () => {
              cause();

              assert.deepStrictEqual(
                await write(path, "new", opts),
                error(reason),
              );

              assert.deepStrictEqual(await tree(), TREE);
            });
          }
        }
      }

      it("seek()", async () => {
        failMethods({seek: "UnknownError"});

        assert.deepStrictEqual(
          await write("a.txt", "new", {append: true}),
          error("eio"),
        );

        assert.deepStrictEqual(await tree(), TREE);
      });

      it("doesn't leave the writable open", async () => {
        failMethods({write: "QuotaExceededError"});
        await write("a.txt");

        const root = await navigator.storage.getDirectory();
        const files = await root.getDirectoryHandle("hologram_files");

        // An open writable would block it.
        await files.removeEntry("a.txt");
      });

      it("gives the first error when the cleanup fails too", async () => {
        failMethods({abort: "UnknownError", write: "QuotaExceededError"});

        // The writable stays open, so the new file can't be removed either.
        assert.deepStrictEqual(await write("new.txt"), error("enospc"));
      });

      it("lets the next write work", async () => {
        const {storage} = navigator;

        failMethods({write: "QuotaExceededError"});
        await write("new.txt", "first", {exclusive: true});
        setStorage(storage);

        assert.deepStrictEqual(
          await write("new.txt", "second", {exclusive: true}),
          ok(Type.nil()),
        );

        await assertContent("new.txt", "second");
      });
    });
  });
});
