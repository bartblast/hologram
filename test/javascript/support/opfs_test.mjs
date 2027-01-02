"use strict";

/* eslint-disable hologram/no-term-field-access -- a File's text() is not a term */

// The Blob of jsdom can't be read.
import {Blob, File} from "node:buffer";

import {assert, defineRuntimeGlobals, installOpfs} from "./helpers.mjs";

defineRuntimeGlobals();

describe("installOpfs()", () => {
  let locksDescriptor, opfs, root, storageDescriptor;

  const assertFails = async (promise, name) => {
    const error = await promise.then(
      () => null,
      (error) => error,
    );

    assert.equal(error?.name, name);
  };

  const install = async (opts) => {
    opfs = installOpfs(opts);
    root = await navigator.storage.getDirectory();
  };

  const namesIn = async (directory) => {
    const names = [];

    for await (const name of directory.keys()) {
      names.push(name);
    }

    return names;
  };

  const open = async (name, opts) => {
    const handle = await root.getFileHandle(name, {create: true});

    return handle.createWritable(opts);
  };

  const read = async (name, directory = root) => {
    const handle = await directory.getFileHandle(name);
    const file = await handle.getFile();

    return file.text();
  };

  const write = async (name, data) => {
    const writable = await open(name);

    await writable.write(data);
    await writable.close();
  };

  const restore = (key, descriptor) => {
    if (descriptor) {
      Object.defineProperty(navigator, key, descriptor);
    } else {
      delete navigator[key];
    }
  };

  beforeEach(async () => {
    locksDescriptor = Object.getOwnPropertyDescriptor(navigator, "locks");
    storageDescriptor = Object.getOwnPropertyDescriptor(navigator, "storage");

    await install();
  });

  afterEach(() => {
    restore("locks", locksDescriptor);
    restore("storage", storageDescriptor);
  });

  describe("handles", () => {
    it("make a file and a directory only with create", async () => {
      await assertFails(root.getFileHandle("a"), "NotFoundError");
      await assertFails(root.getDirectoryHandle("dir"), "NotFoundError");

      const dir = await root.getDirectoryHandle("dir", {create: true});
      await dir.getDirectoryHandle("sub", {create: true});
      await dir.getFileHandle("a", {create: true});

      assert.deepStrictEqual(await namesIn(root), ["dir"]);
      assert.deepStrictEqual(await namesIn(dir), ["sub", "a"]);
      assert.equal(await read("a", dir), "");
    });

    it("keep what is there with create", async () => {
      opfs.files.set("a", "abc");
      opfs.files.set("dir", new Map([["b", "b"]]));

      await root.getFileHandle("a", {create: true});
      const dir = await root.getDirectoryHandle("dir", {create: true});

      assert.equal(await read("a"), "abc");
      assert.deepStrictEqual(await namesIn(dir), ["b"]);
    });

    it("don't take an entry of the other kind", async () => {
      opfs.files.set("a", "abc");
      opfs.files.set("dir", new Map());

      for (const create of [false, true]) {
        await assertFails(
          root.getDirectoryHandle("a", {create}),
          "TypeMismatchError",
        );

        await assertFails(
          root.getFileHandle("dir", {create}),
          "TypeMismatchError",
        );
      }
    });

    it("refuse the names Chrome refuses", async () => {
      for (const name of ["", ".", "..", "a/b", "a\\b"]) {
        await assertFails(
          root.getFileHandle(name, {create: true}),
          "TypeError",
        );

        await assertFails(
          root.getDirectoryHandle(name, {create: true}),
          "TypeError",
        );

        await assertFails(root.removeEntry(name), "TypeError");
      }
    });

    it("take a backslash with allowBackslash", async () => {
      await install({allowBackslash: true});
      await root.getFileHandle("a\\b", {create: true});

      assert.deepStrictEqual(await namesIn(root), ["a\\b"]);
    });

    it("take a lone surrogate as U+FFFD", async () => {
      await root.getFileHandle("\u{D800}", {create: true});

      assert.deepStrictEqual(await namesIn(root), ["\u{FFFD}"]);
    });

    const spellings = [
      ["nothing", {}, []],
      ["case with foldCase", {foldCase: true}, ["\u00E9"]],
      [
        "composition with foldComposition",
        {foldComposition: true},
        ["E\u0301"],
      ],
      [
        "case and composition with both",
        {foldCase: true, foldComposition: true},
        ["\u00E9", "E\u0301", "e\u0301"],
      ],
    ];

    for (const [label, opts, sameNames] of spellings) {
      it(`ignore ${label} in names`, async () => {
        await install(opts);
        const dir = await root.getDirectoryHandle("\u00C9", {create: true});
        await dir.getFileHandle("\u00C9", {create: true});

        for (const name of ["\u00E9", "E\u0301", "e\u0301"]) {
          if (sameNames.includes(name)) {
            const sameDir = await root.getDirectoryHandle(name, {create: true});
            await sameDir.getFileHandle(name, {create: true});
          } else {
            await assertFails(root.getDirectoryHandle(name), "NotFoundError");
            await assertFails(dir.getFileHandle(name), "NotFoundError");
          }
        }

        assert.deepStrictEqual(await namesIn(root), ["\u00C9"]);
        assert.deepStrictEqual(await namesIn(dir), ["\u00C9"]);
      });
    }

    it("ignore the order of combining marks with case and composition", async () => {
      await install({foldCase: true, foldComposition: true});
      await root.getDirectoryHandle("\u03B1\u0345\u0301", {create: true});

      await root.getDirectoryHandle("\u03B1\u0301\u0345");
    });

    it("find an entry that was made again in another spelling", async () => {
      await install({foldCase: true});
      const handle = await root.getFileHandle("a", {create: true});
      await root.removeEntry("A");
      await root.getFileHandle("A", {create: true});

      const writable = await handle.createWritable();
      await assertFails(root.removeEntry("a"), "NoModificationAllowedError");
      await writable.write("abc");
      await writable.close();

      assert.deepStrictEqual(await namesIn(root), ["A"]);
      assert.equal(await read("a"), "abc");
    });

    it("fail once what they are for is gone", async () => {
      const dir = await root.getDirectoryHandle("dir", {create: true});
      const file = await dir.getFileHandle("a", {create: true});

      await root.removeEntry("dir", {recursive: true});

      await assertFails(namesIn(dir), "NotFoundError");
      await assertFails(
        dir.getFileHandle("b", {create: true}),
        "NotFoundError",
      );
      await assertFails(file.getFile(), "NotFoundError");
      await assertFails(file.createWritable(), "NotFoundError");
    });
  });

  describe("removeEntry()", () => {
    it("removes a file and an empty directory", async () => {
      opfs.files.set("a", "a");
      opfs.files.set("dir", new Map());

      await root.removeEntry("a");
      await root.removeEntry("dir");

      assert.deepStrictEqual(await namesIn(root), []);
    });

    it("missing entry", async () => {
      await assertFails(root.removeEntry("a"), "NotFoundError");
    });

    it("directory with entries", async () => {
      opfs.files.set("dir", new Map([["a", "a"]]));

      await assertFails(root.removeEntry("dir"), "InvalidModificationError");

      await root.removeEntry("dir", {recursive: true});
      assert.deepStrictEqual(await namesIn(root), []);
    });

    for (const method of ["abort", "close"]) {
      it(`fails until ${method}() of every open writable`, async () => {
        const dir = await root.getDirectoryHandle("dir", {create: true});
        const file = await dir.getFileHandle("a", {create: true});
        await dir.getFileHandle("b", {create: true});
        const writable1 = await file.createWritable();
        const writable2 = await file.createWritable();

        await writable1[method]();

        await assertFails(dir.removeEntry("a"), "NoModificationAllowedError");

        await assertFails(
          root.removeEntry("dir", {recursive: true}),
          "NoModificationAllowedError",
        );

        await dir.removeEntry("b");
        await writable2[method]();
        await root.removeEntry("dir", {recursive: true});
      });
    }
  });

  describe("createWritable()", () => {
    it("replaces the content on close()", async () => {
      opfs.files.set("a", "old");

      const writable = await open("a");
      await writable.write("new ");
      await writable.write(new Uint8Array([0, 98, 99]).subarray(1));
      await writable.write(new TextEncoder().encode("d").buffer);
      await writable.write(new Blob(["e"]));

      assert.equal(await read("a"), "old");

      await writable.close();

      assert.equal(await read("a"), "new bcde");
    });

    it("keeps the old content on abort()", async () => {
      opfs.files.set("a", "old");

      const writable = await open("a");
      await writable.write("new");
      await writable.abort();

      assert.equal(await read("a"), "old");
      assert.lengthOf(opfs.commits, 0);
    });

    it("keeps the data with keepExistingData", async () => {
      opfs.files.set("a", "aaaaa");

      const writable = await open("a", {keepExistingData: true});
      await writable.write("xy");
      await writable.close();

      assert.equal(await read("a"), "xyaaa");
    });

    it("writes at the position of seek()", async () => {
      opfs.files.set("a", "abc");

      const writable = await open("a", {keepExistingData: true});
      await writable.seek(3);
      await writable.write("d");
      await writable.seek(6);
      await writable.write("g");
      await writable.close();

      assert.equal(await read("a"), "abcd\0\0g");
    });

    it("cuts and extends with truncate()", async () => {
      const writable = await open("a");
      await writable.write("abc");
      await writable.truncate(1);
      await writable.write("d");
      await writable.truncate(3);
      await writable.close();

      assert.equal(await read("a"), "ad\0");
    });

    it("runs the calls in order without waiting for them", async () => {
      const writable = await open("a");

      writable.write(new Blob(["a"]));
      writable.write("b");
      await writable.close();

      assert.equal(await read("a"), "ab");
    });

    it("keeps the content of the writable closed last", async () => {
      const writable1 = await open("a");
      const writable2 = await open("a");

      await writable1.write("1");
      await writable2.write("2");
      await writable2.close();
      await writable1.close();

      assert.equal(await read("a"), "1");
    });

    it("can't be used once closed", async () => {
      const writable = await open("a");
      await writable.close();

      await assertFails(writable.write("a"), "TypeError");
      await assertFails(writable.close(), "TypeError");
      await writable.abort();
    });

    it("commits nothing after a failed write", async () => {
      opfs.files.set("a", "old");
      opfs.files.set("gone", "gone");

      const source = await (await root.getFileHandle("gone")).getFile();
      await root.removeEntry("gone");

      const writable = await open("a");
      await writable.write("new");
      await assertFails(writable.write(source), "NotFoundError");
      await assertFails(writable.close(), "TypeError");

      assert.equal(await read("a"), "old");
      await root.removeEntry("a");
    });

    it("changes the modification time only when something was written", async () => {
      const change = async (callback) => {
        opfs.files.set("a", new File(["abc"], "a", {lastModified: 1}));

        const writable = await open("a", {keepExistingData: true});
        await callback(writable);
        await writable.close();

        const file = await (await root.getFileHandle("a")).getFile();
        assert.equal(await file.text(), "abc");

        return file.lastModified !== 1;
      };

      assert.isFalse(await change(() => {}));
      assert.isFalse(await change((writable) => writable.write("")));
      assert.isTrue(await change((writable) => writable.write("a")));
      assert.isTrue(await change((writable) => writable.truncate(3)));
    });
  });

  describe("getFile()", () => {
    const fileOf = async (name) => (await root.getFileHandle(name)).getFile();

    it("gives the modification time the file got first", async () => {
      opfs.files.set("a", "a");
      const {lastModified} = await fileOf("a");

      await new Promise((resolve) => setTimeout(resolve, 5));

      assert.equal((await fileOf("a")).lastModified, lastModified);
    });

    it("reads in every way", async () => {
      opfs.files.set("a", "abcdef");
      const file = await fileOf("a");

      assert.instanceOf(file, File);
      assert.equal(file.name, "a");
      assert.equal(file.size, 6);
      assert.equal(await file.text(), "abcdef");
      assert.equal((await file.arrayBuffer()).byteLength, 6);
      assert.equal(await new Response(file.stream()).text(), "abcdef");
      assert.equal(await file.slice(1, -1).text(), "bcde");
      assert.equal(await file.slice(1, -1).slice(-3, 9).text(), "cde");
      assert.equal(await file.slice(4, 2).text(), "");

      assert.deepStrictEqual(
        await file.slice(0, 2).bytes(),
        new Uint8Array([97, 98]),
      );
    });

    it("gives a File that can't be read once the file was replaced", async () => {
      opfs.files.set("a", "a");
      const file = await fileOf("a");
      const slice = file.slice(0, 1);

      await write("a", "new");

      await assertFails(file.text(), "NotReadableError");
      await assertFails(slice.text(), "NotReadableError");
      await assertFails(file.stream().getReader().read(), "NotReadableError");
      assert.equal(file.size, 1);
      assert.equal(await read("a"), "new");
    });

    it("gives a File that can't be read once the file was removed", async () => {
      for (const readReplacedFiles of [false, true]) {
        await install({readReplacedFiles});
        opfs.files.set("a", "a");

        const file = await fileOf("a");
        await root.removeEntry("a");

        await assertFails(file.text(), "NotFoundError");
      }
    });

    it("gives the new content cut to the old size with readReplacedFiles", async () => {
      await install({readReplacedFiles: true});
      opfs.files.set("a", "abc");

      const file = await fileOf("a");
      await write("a", "vwxyz");

      assert.equal(await file.text(), "vwx");
      assert.equal(await file.slice(1).text(), "wx");
      assert.equal(await new Response(file.stream()).text(), "vwx");
    });

    it("gives the time the file has now, in whole seconds, with readReplacedFiles", async () => {
      await install({readReplacedFiles: true});
      opfs.files.set("a", new File(["a"], "a", {lastModified: 1999}));

      const file = await fileOf("a");
      assert.equal(file.lastModified, 1000);

      opfs.files.set("a", new File(["b"], "a", {lastModified: 3001}));
      assert.equal(file.lastModified, 3000);
    });

    it("gives a stream that fails when the file is replaced between two chunks", async () => {
      opfs.files.set("a", new Uint8Array(100_000));

      const reader = (await fileOf("a")).stream().getReader();
      const {value} = await reader.read();
      assert.isBelow(value.length, 100_000);

      await write("a", "new");

      await assertFails(reader.read(), "NotReadableError");
    });
  });

  describe("navigator.locks", () => {
    it("stays when the page has it", () => {
      const locks = {};

      Object.defineProperty(navigator, "locks", {
        configurable: true,
        value: locks,
      });

      installOpfs();

      assert.strictEqual(navigator.locks, locks);
    });

    describe("when missing", () => {
      const pause = () => new Promise((resolve) => setTimeout(resolve, 1));

      beforeEach(() => {
        Object.defineProperty(navigator, "locks", {
          configurable: true,
          value: undefined,
        });

        installOpfs();
      });

      it("gives a lock to one request at a time, in order", async () => {
        const events = [];

        const results = await Promise.all(
          [1, 2, 3].map((number) =>
            navigator.locks.request("a", async () => {
              events.push(`start ${number}`);
              await pause();
              events.push(`end ${number}`);

              return number;
            }),
          ),
        );

        assert.deepStrictEqual(results, [1, 2, 3]);

        assert.deepStrictEqual(events, [
          "start 1",
          "end 1",
          "start 2",
          "end 2",
          "start 3",
          "end 3",
        ]);
      });

      it("gives a shared lock to several requests, but not beside an exclusive one", async () => {
        const events = [];

        const request = (label, mode) =>
          navigator.locks.request("a", {mode}, async () => {
            events.push(`start ${label}`);
            await pause();
            events.push(`end ${label}`);
          });

        await Promise.all([
          request("1", "shared"),
          request("2", "shared"),
          request("3", "exclusive"),
          request("4", "shared"),
        ]);

        assert.sameMembers(events.slice(0, 2), ["start 1", "start 2"]);

        assert.deepStrictEqual(events.slice(4), [
          "start 3",
          "end 3",
          "start 4",
          "end 4",
        ]);
      });

      it("keeps locks of different names apart", async () => {
        const result = await navigator.locks.request("a", () =>
          navigator.locks.request("b", () => "b"),
        );

        assert.equal(result, "b");
      });

      it("releases the lock when the callback fails", async () => {
        const failing = navigator.locks.request("a", async () => {
          throw new RangeError("failed");
        });

        await assertFails(failing, "RangeError");

        assert.equal(await navigator.locks.request("a", () => 1), 1);
      });
    });

    describe("with droppableLocks", () => {
      beforeEach(() => install({droppableLocks: true}));

      it("dropLocks() releases a lock, and its callback goes on", async () => {
        const {promise, resolve: goOn} = Promise.withResolvers();
        const events = [];

        const holding = navigator.locks.request("a", async () => {
          events.push("start");
          await promise;
          events.push("end");
        });

        // Time for the callback to start.
        await new Promise((resolve) => setTimeout(resolve));
        opfs.dropLocks();

        await assertFails(holding, "AbortError");
        await navigator.locks.request("a", () => events.push("other"));

        goOn();
        await new Promise((resolve) => setTimeout(resolve));

        assert.deepStrictEqual(events, ["start", "other", "end"]);
      });

      it("dropLocks() drops a request that waits, without running its callback", async () => {
        const {promise, resolve: release} = Promise.withResolvers();
        let isRun = false;

        const holding = navigator.locks.request("a", () => promise);

        const waiting = navigator.locks.request("a", () => {
          isRun = true;
        });

        // Time for the first request to get the lock.
        await new Promise((resolve) => setTimeout(resolve));
        opfs.dropLocks();

        await assertFails(holding, "AbortError");
        await assertFails(waiting, "AbortError");

        release();
        await new Promise((resolve) => setTimeout(resolve));

        assert.isFalse(isRun);
      });
    });
  });
});
