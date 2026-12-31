"use strict";

import {File} from "node:buffer";

import {
  assert,
  defineRuntimeGlobals,
  droppedFile,
  droppedFolder,
  installOpfs,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import DroppedFileRegistry from "../../assets/js/dropped_file_registry.mjs";
import ERTS from "../../assets/js/erts.mjs";
import FileSystem from "../../assets/js/file_system.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("FileSystem", () => {
  let opfs, originalStorage;

  const error = (reason) => Type.tuple([Type.atom("error"), Type.atom(reason)]);
  const ok = (value) => Type.tuple([Type.atom("ok"), value]);

  const charlists = (names) =>
    Type.list(names.map((name) => Type.charlist(name)));

  const setStorage = (storage) =>
    Object.defineProperty(navigator, "storage", {
      configurable: true,
      value: storage,
    });

  beforeEach(() => {
    originalStorage = Object.getOwnPropertyDescriptor(navigator, "storage");
    opfs = installOpfs();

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

  afterEach(() => {
    DroppedFileRegistry.entries = new Map();
    ERTS.workingDirectory = "/";

    if (originalStorage) {
      Object.defineProperty(navigator, "storage", originalStorage);
    } else {
      delete navigator.storage;
    }
  });

  describe("paths", () => {
    const readable = [
      ["/a.txt", "a"],
      ["//dir///b.txt", "bb"],
      ["/./dir/./b.txt", "bb"],
      ["/dir/../a.txt", "a"],
      ["/dir/sub/../../a.txt", "a"],
      ["/../../a.txt", "a"],
      ["a.txt", "a"],
      ["./dir/b.txt", "bb"],
      ["../a.txt", "a"],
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
      ["/a.txt/", "enotdir"],
      ["/a.txt/.", "enotdir"],
      ["/a.txt/..", "enotdir"],
      ["/a.txt/b.txt", "enotdir"],
      ["/a.txt/../a.txt", "enotdir"],
      ["/dir/b.txt/", "enotdir"],
      // A directory used as a file
      ["/", "eisdir"],
      ["/..", "eisdir"],
      [".", "eisdir"],
      ["/dir", "eisdir"],
      ["/dir/", "eisdir"],
      ["/dir/sub/..", "eisdir"],
      // Nothing there
      ["/nonexistent", "enoent"],
      ["/nonexistent/", "enoent"],
      ["/nonexistent/../a.txt", "enoent"],
      ["/dir/nonexistent/c.txt", "enoent"],
      // The byte 255, which isn't valid UTF-8
      ["/\u{DCFF}", "enoent"],
    ];

    for (const [path, reason] of failing) {
      it(`${JSON.stringify(path)} gives ${reason}`, async () => {
        const result = await FileSystem.readFile(path);

        assert.deepStrictEqual(result, error(reason));
      });
    }

    it("start at the working directory when they aren't absolute", async () => {
      ERTS.workingDirectory = "/dir/sub";

      assert.deepStrictEqual(
        await FileSystem.readFile("c.txt"),
        ok(Bitstring.fromBytes([99, 99, 99])),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("../b.txt"),
        ok(Bitstring.fromBytes([98, 98])),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("/a.txt"),
        ok(Bitstring.fromBytes([97])),
      );
    });

    it("use the working directory of the time of the call", async () => {
      ERTS.workingDirectory = "/dir";
      const promise = FileSystem.readFile("b.txt");
      ERTS.workingDirectory = "/";

      assert.deepStrictEqual(await promise, ok(Bitstring.fromBytes([98, 98])));
    });

    it("don't lead to what is beside the root directory", async () => {
      opfs.files.set("hologram_page_snapshot_1", "snapshot");

      const result = await FileSystem.readFile("/../hologram_page_snapshot_1");

      assert.deepStrictEqual(result, error("enoent"));
    });
  });

  describe("before the first write", () => {
    beforeEach(() => {
      opfs.files.delete("hologram_files");
    });

    it("the root directory is there", async () => {
      const [status] = Type.tupleToArray(await FileSystem.info("/"));

      assert.deepStrictEqual(status, Type.atom("ok"));
    });

    it("the root directory has only $hologram", async () => {
      const result = await FileSystem.listDirectory("/");

      assert.deepStrictEqual(result, ok(charlists(["$hologram"])));
    });

    it("no other path is there", async () => {
      assert.deepStrictEqual(
        await FileSystem.readFile("/a.txt"),
        error("enoent"),
      );

      assert.deepStrictEqual(
        await FileSystem.readFile("/dir/a.txt"),
        error("enoent"),
      );
    });

    it("reading doesn't make the root directory", async () => {
      await FileSystem.listDirectory("/");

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

        const result = await FileSystem.readFile("/a.txt");

        assert.deepStrictEqual(result, error(reason));
      });
    }

    it("a name that the browser doesn't accept", async () => {
      const files = {
        getFileHandle: () => Promise.reject(new TypeError("Name not allowed")),
      };

      const root = {getDirectoryHandle: async () => files};
      setStorage({getDirectory: async () => root});

      const result = await FileSystem.readFile("/a.txt");

      assert.deepStrictEqual(result, error("einval"));
    });

    it("an error that isn't the browser's is thrown", async () => {
      const bug = new TypeError("my bug");
      setStorage({getDirectory: () => Promise.reject(bug)});

      let thrown;

      try {
        await FileSystem.readFile("/a.txt");
      } catch (error) {
        thrown = error;
      }

      assert.equal(thrown, bug);
    });

    it("no OPFS", async () => {
      setStorage({});

      assert.deepStrictEqual(
        await FileSystem.readFile("/a.txt"),
        error("enotsup"),
      );
    });

    it("no storage, as on a page without a secure context", async () => {
      setStorage(undefined);

      assert.deepStrictEqual(await FileSystem.info("/"), error("enotsup"));
    });
  });

  describe("what was dropped on the page", () => {
    const DROPS = "/$hologram/drops";
    const MODIFIED_AT = Date.UTC(2026, 6, 1, 12, 30, 15, 999);

    const file = (name, content) =>
      new File([content], name, {lastModified: MODIFIED_AT});

    const text = (content) =>
      ok(Bitstring.fromBytes(new TextEncoder().encode(content)));

    const info = (size, type, time, mode) =>
      ok(
        Type.tuple([
          Type.atom("file_info"),
          Type.integer(size),
          Type.atom(type),
          Type.atom("read"),
          ...Array(3).fill(Type.integer(time)),
          Type.integer(mode),
          Type.integer(1),
          ...Array(5).fill(Type.integer(0)),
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
      [`/dir/../$hologram/drops/id_1/notes.txt`, "note"],
      [`${DROPS}/id_2/photos/b.png`, "bbb"],
      [`${DROPS}/id_2/photos/sub/d.png`, "ddddd"],
      [`${DROPS}/id_2/photos/sub/../a.png`, "aa"],
      ["/$hologram/../a.txt", "a"],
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
      ["/dir/$hologram", "enoent"],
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
      ["/$hologram", ["drops"]],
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
      ["/$hologram", info(0, "directory", 0, 0o40555)],
      [DROPS, info(0, "directory", 0, 0o40555)],
      [`${DROPS}/id_1`, info(0, "directory", 0, 0o40555)],
      [`${DROPS}/id_1/notes.txt`, info(4, "regular", modifiedAt, 0o100444)],
      [`${DROPS}/id_2/photos`, info(0, "directory", 0, 0o40555)],
      [`${DROPS}/id_2/photos/b.png`, info(3, "regular", modifiedAt, 0o100444)],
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
        await FileSystem.readFile("/$hologram/../a.txt"),
        error("enotsup"),
      );
    });

    it("a File without an entry", async () => {
      DroppedFileRegistry.put("id_1", file("plain.txt", "plain"));

      const path = `${DROPS}/id_1/plain.txt`;

      assert.deepStrictEqual(await FileSystem.readFile(path), text("plain"));

      assert.deepStrictEqual(
        await FileSystem.info(path),
        info(5, "regular", modifiedAt, 0o100444),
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
        info(0, "regular", modifiedAt, 0o100444),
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
        info(4, "regular", modifiedAt, 0o100444),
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

    it("a folder that can't be read anymore", async () => {
      const folder = droppedFolder("photos", []);

      folder.createReader = () => ({
        readEntries: (_resolve, reject) =>
          reject(new DOMException("", "NotReadableError")),
      });

      DroppedFileRegistry.put("id_2", folder);

      assert.deepStrictEqual(
        await FileSystem.listDirectory(`${DROPS}/id_2/photos`),
        error("eio"),
      );
    });
  });

  describe("info()", () => {
    it("doesn't read a file of OPFS", async () => {
      const file = new File(["a"], "a.txt");

      file.slice = () => {
        throw new Error("read");
      };

      opfs.files.get("hologram_files").set("a.txt", file);

      const [status] = Type.tupleToArray(await FileSystem.info("/a.txt"));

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

        const [, info] = Type.tupleToArray(await FileSystem.info("/dated.txt"));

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
      assert.deepStrictEqual(await type("/dir/b.txt"), Type.atom("regular"));
    });

    it("directory", async () => {
      assert.deepStrictEqual(await type("/dir/"), Type.atom("directory"));
    });
  });

  describe("listDirectory()", () => {
    it("directory", async () => {
      const result = await FileSystem.listDirectory("/dir");

      assert.deepStrictEqual(
        result,
        ok(Type.list([Type.charlist("b.txt"), Type.charlist("sub")])),
      );
    });

    it("root directory", async () => {
      const result = await FileSystem.listDirectory("/");

      assert.deepStrictEqual(
        result,
        ok(charlists(["$hologram", "a.txt", "dir"])),
      );
    });

    it("file", async () => {
      const result = await FileSystem.listDirectory("/a.txt");

      assert.deepStrictEqual(result, error("enotdir"));
    });
  });

  describe("setWorkingDirectory()", () => {
    it("removes the parts that lead nowhere from the path", async () => {
      const result = await FileSystem.setWorkingDirectory("dir//./sub/../sub/");

      assert.deepStrictEqual(result, ok(Type.charlist("/dir/sub")));
      assert.equal(ERTS.workingDirectory, "/dir/sub");
    });

    it("root directory", async () => {
      ERTS.workingDirectory = "/dir";

      await FileSystem.setWorkingDirectory("..");

      assert.equal(ERTS.workingDirectory, "/");
    });

    it("counts the last call, even when an earlier one takes longer", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory("/dir/sub/../sub/../sub"),
        FileSystem.setWorkingDirectory("/dir"),
      ]);

      assert.equal(ERTS.workingDirectory, "/dir");
    });

    it("starts a relative path at the directory the call before set", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory("/dir"),
        FileSystem.setWorkingDirectory("sub"),
      ]);

      assert.equal(ERTS.workingDirectory, "/dir/sub");
    });

    it("works after a call that threw", async () => {
      const {storage} = navigator;
      setStorage({getDirectory: () => Promise.reject(new TypeError("my bug"))});
      await FileSystem.setWorkingDirectory("/dir").catch(() => {});
      setStorage(storage);

      await FileSystem.setWorkingDirectory("/dir");

      assert.equal(ERTS.workingDirectory, "/dir");
    });

    it("keeps the old one after an error", async () => {
      ERTS.workingDirectory = "/dir";

      const result = await FileSystem.setWorkingDirectory("b.txt");

      assert.deepStrictEqual(result, error("enotdir"));
      assert.equal(ERTS.workingDirectory, "/dir");
    });
  });
});
