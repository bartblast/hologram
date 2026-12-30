"use strict";

import {assert, defineRuntimeGlobals, installOpfs} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import ERTS from "../../assets/js/erts.mjs";
import FileSystem from "../../assets/js/file_system.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("FileSystem", () => {
  let opfs, originalStorage;

  const error = (reason) => Type.tuple([Type.atom("error"), Type.atom(reason)]);
  const ok = (value) => Type.tuple([Type.atom("ok"), value]);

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
    FileSystem.workingDirectory = "/";

    if (originalStorage) {
      Object.defineProperty(navigator, "storage", originalStorage);
    } else {
      delete navigator.storage;
    }
  });

  it("is what ERTS gives the ports", () => {
    assert.equal(ERTS.fileSystem, FileSystem);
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
      FileSystem.workingDirectory = "/dir/sub";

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
      FileSystem.workingDirectory = "/dir";
      const promise = FileSystem.readFile("b.txt");
      FileSystem.workingDirectory = "/";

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

    it("the root directory is empty", async () => {
      const result = await FileSystem.listDirectory("/");

      assert.deepStrictEqual(result, ok(Type.list()));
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

  describe("info()", () => {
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

    it("file", async () => {
      const result = await FileSystem.listDirectory("/a.txt");

      assert.deepStrictEqual(result, error("enotdir"));
    });
  });

  describe("setWorkingDirectory()", () => {
    it("removes the parts that lead nowhere from the path", async () => {
      const result = await FileSystem.setWorkingDirectory("dir//./sub/../sub/");

      assert.deepStrictEqual(result, ok(Type.charlist("/dir/sub")));
      assert.equal(FileSystem.workingDirectory, "/dir/sub");
    });

    it("root directory", async () => {
      FileSystem.workingDirectory = "/dir";

      await FileSystem.setWorkingDirectory("..");

      assert.equal(FileSystem.workingDirectory, "/");
    });

    it("counts the last call, even when an earlier one takes longer", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory("/dir/sub/../sub/../sub"),
        FileSystem.setWorkingDirectory("/dir"),
      ]);

      assert.equal(FileSystem.workingDirectory, "/dir");
    });

    it("starts a relative path at the directory the call before set", async () => {
      await Promise.all([
        FileSystem.setWorkingDirectory("/dir"),
        FileSystem.setWorkingDirectory("sub"),
      ]);

      assert.equal(FileSystem.workingDirectory, "/dir/sub");
    });

    it("works after a call that threw", async () => {
      const {storage} = navigator;
      setStorage({getDirectory: () => Promise.reject(new TypeError("my bug"))});
      await FileSystem.setWorkingDirectory("/dir").catch(() => {});
      setStorage(storage);

      await FileSystem.setWorkingDirectory("/dir");

      assert.equal(FileSystem.workingDirectory, "/dir");
    });

    it("keeps the old one after an error", async () => {
      FileSystem.workingDirectory = "/dir";

      const result = await FileSystem.setWorkingDirectory("b.txt");

      assert.deepStrictEqual(result, error("enotdir"));
      assert.equal(FileSystem.workingDirectory, "/dir");
    });
  });
});
