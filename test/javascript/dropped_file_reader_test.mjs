"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import DroppedFileReader from "../../assets/js/dropped_file_reader.mjs";

defineRuntimeGlobals();

describe("DroppedFileReader", () => {
  // The position after which a stream starts at a slice.
  const MAX_SKIP = 65_536;

  let content, fileCount, reader, streams;

  // Gives a File-like object whose streams give the chunks, and then end, or fail when there is an error. A
  // failed stream gives a TypeError, as in Chrome and Firefox, and only the other reads give the error. The
  // size is the one the browser tells, which slices are cut to.
  const fakeFile = (chunks, {error = null, size = null} = {}) => {
    const text = chunks.join("");
    const fileSize = size ?? text.length;

    const stream = (streamChunks, label) => {
      const queue = [...streamChunks];
      const state = {isCancelled: false, label, pullCount: 0};

      streams.push(state);

      return new ReadableStream(
        {
          cancel: () => {
            state.isCancelled = true;
          },
          pull: (controller) => {
            state.pullCount += 1;

            if (queue.length > 0) {
              controller.enqueue(new TextEncoder().encode(queue.shift()));
            } else if (error) {
              controller.error(new TypeError("network error"));
            } else {
              controller.close();
            }
          },
        },
        {highWaterMark: 0},
      );
    };

    const arrayBuffer = async () => {
      if (error) {
        throw error;
      }

      return new ArrayBuffer(0);
    };

    return {
      arrayBuffer,
      size: fileSize,
      slice: (from) => ({
        // A part of a file with the size 0 is empty without an error.
        arrayBuffer: async () =>
          fileSize === 0 ? new ArrayBuffer(0) : arrayBuffer(),
        stream: () => stream([text.slice(from, fileSize)], `slice ${from}`),
      }),
      stream: () => stream(chunks, "file"),
    };
  };

  const read = async (from, to) =>
    new TextDecoder().decode(await reader.read(from, to));

  const labels = () => streams.map(({label}) => label);

  beforeEach(() => {
    content = fakeFile(["abc", "def", "gh"]);
    fileCount = 0;
    streams = [];

    reader = new DroppedFileReader(async () => {
      fileCount += 1;

      if (content instanceof Error) {
        throw content;
      }

      return content;
    });
  });

  it("reads the parts from one stream", async () => {
    assert.equal(await read(0, 2), "ab");
    assert.equal(await read(2, 7), "cdefg");
    assert.equal(await read(7, 9), "h");
    assert.deepStrictEqual(labels(), ["file"]);
    assert.equal(await read(8, 9), "");
  });

  it("pulls only the chunks that it needs", async () => {
    await read(0, 1);
    await read(1, 3);
    assert.equal(streams[0].pullCount, 1);

    await read(3, 4);
    assert.equal(streams[0].pullCount, 2);
  });

  it("doesn't start a stream to read nothing", async () => {
    assert.equal(await read(0, 0), "");
    assert.equal(fileCount, 0);
  });

  it("gives a copy that doesn't hold the chunk", async () => {
    assert.equal((await reader.read(0, 1)).byteLength, 1);
  });

  it("starts a new stream at another position, and cancels the old one", async () => {
    await read(0, 2);

    assert.equal(await read(5, 7), "fg");
    assert.equal(await read(1, 3), "bc");
    assert.deepStrictEqual(labels(), ["file", "file", "file"]);

    assert.deepStrictEqual(
      streams.map(({isCancelled}) => isCancelled),
      [true, true, false],
    );
  });

  it("starts at a slice only when there is much to skip", async () => {
    content = fakeFile(["a".repeat(MAX_SKIP), "bcd"]);

    assert.equal(await read(MAX_SKIP, MAX_SKIP + 1), "b");
    assert.equal(await read(MAX_SKIP + 2, MAX_SKIP + 9), "d");
    assert.deepStrictEqual(labels(), ["file", `slice ${MAX_SKIP + 2}`]);
  });

  it("gives nothing past the end", async () => {
    assert.equal(await read(9, 12), "");
    assert.equal(await read(2 ** 63, 2 ** 64), "");
  });

  describe("a file that grew", () => {
    it("is read to its end in Firefox, which keeps the old size", async () => {
      content = fakeFile(["abc", "def"], {size: 3});

      assert.equal(await read(0, 9), "abcdef");
      assert.equal(await read(6, 9), "");

      // Also after a move near the start, as the one past a byte order mark.
      assert.equal(await read(1, 9), "bcdef");
    });

    it("is read on in Firefox when it grows after its end was read", async () => {
      content = fakeFile(["abc"]);

      assert.equal(await read(0, 9), "abc");
      assert.equal(await read(3, 9), "");

      content = fakeFile(["abc", "def"], {size: 3});
      assert.equal(await read(3, 9), "def");
    });

    it("is read on in Chrome and Safari, where the stream stops at the old size", async () => {
      await read(0, 8);
      content = fakeFile(["abcdefgh", "ij"]);

      assert.equal(await read(8, 20), "ij");
      assert.equal(await read(10, 20), "");

      content = fakeFile(["abcdefghijk"]);
      assert.equal(await read(10, 20), "k");
    });

    it("is read on within one read", async () => {
      await read(0, 1);
      content = fakeFile(["abcdefghij"]);

      assert.equal(await read(1, 20), "bcdefghij");
    });
  });

  it("a file that shrank in Firefox, which keeps the old size, ends", async () => {
    content = fakeFile(["ab"], {size: 6});

    assert.equal(await read(0, 9), "ab");
    assert.equal(await read(2, 9), "");
  });

  it("a file that was deleted after the stream was started is read to its end", async () => {
    await read(0, 1);
    content = new DOMException("", "NotFoundError");

    assert.equal(await read(1, 20), "bcdefgh");
    assert.equal(await read(8, 20), "");
  });

  it("a file that grew after its end was read, and then was deleted, gives the error", async () => {
    content = fakeFile(["abc"]);
    await read(0, 9);

    content = fakeFile(["abcdef"]);
    assert.equal(await read(3, 4), "d");

    content = new DOMException("", "NotFoundError");
    let error = null;

    try {
      await read(3, 4);
    } catch (caught) {
      error = caught;
    }

    assert.equal(error, content);
  });

  describe("errors", () => {
    const catchError = async (promise) => {
      try {
        await promise;
      } catch (error) {
        return error;
      }

      return null;
    };

    it("goes on with a new stream when the old one fails", async () => {
      content = fakeFile(["abc"], {
        error: new DOMException("", "NotReadableError"),
      });

      await read(0, 3);
      content = fakeFile(["ABCDEF"]);

      assert.equal(await read(3, 9), "DEF");
    });

    it("gives the browser's error for the file when the new stream fails too", async () => {
      const error = new DOMException("", "AbortError");
      content = fakeFile([], {error, size: 3});

      assert.equal(await catchError(read(0, 9)), error);
      assert.deepStrictEqual(labels(), ["file", "file"]);
    });

    it("tries a new stream once more, as in Chrome when the file changed after it gave the File", async () => {
      const changed = fakeFile([], {
        error: new DOMException("", "NotReadableError"),
        size: MAX_SKIP + 3,
      });

      const files = [changed, fakeFile(["a".repeat(MAX_SKIP + 1), "bc"])];
      reader = new DroppedFileReader(async () => files.shift());

      assert.equal(await read(MAX_SKIP + 1, MAX_SKIP + 9), "bc");

      // It doesn't go through the whole file for that.
      assert.deepStrictEqual(labels(), [
        `slice ${MAX_SKIP + 1}`,
        `slice ${MAX_SKIP + 1}`,
      ]);
    });

    it("gives NotReadableError when only the stream fails", async () => {
      content = fakeFile([], {error: new DOMException("", "AbortError")});
      content.arrayBuffer = async () => new ArrayBuffer(0);

      const error = await catchError(read(0, 9));

      assert.instanceOf(error, DOMException);
      assert.equal(error.name, "NotReadableError");
    });

    it("gives what was read before an error, and the error in the next read", async () => {
      const error = new DOMException("", "NotReadableError");
      content = fakeFile(["abc"], {error});

      assert.equal(await read(0, 9), "abc");

      content = fakeFile([], {error, size: 3});
      assert.equal(await catchError(read(3, 9)), error);

      // The next read starts again.
      content = fakeFile(["abcdef"]);
      assert.equal(await read(3, 9), "def");
    });

    it("gives the error of a deleted file after a move to where a slice is empty, as in Chrome", async () => {
      const error = new DOMException("", "NotFoundError");
      content = fakeFile([], {error});
      content.slice = () => fakeFile([]);

      assert.equal(await catchError(read(MAX_SKIP + 1, MAX_SKIP + 9)), error);
    });

    describe("a stream that fails past the size that Firefox keeps", () => {
      const end = MAX_SKIP + 5;
      const error = new DOMException("", "NotReadableError");
      const chunks = ["a".repeat(MAX_SKIP), "bcdef"];
      const size = MAX_SKIP + 2;

      beforeEach(() => {
        content = fakeFile(chunks, {error, size});

        // Only the stream fails, and a slice past the size is empty.
        content.slice = () => fakeFile([]);
      });

      it("is read on when the file can be read again", async () => {
        await read(0, end);
        content = fakeFile([...chunks, "gh"], {size});

        assert.equal(await read(end, end + 9), "gh");
      });

      it("starts at a slice again when the position was read after the failure", async () => {
        await read(0, end);
        content = fakeFile([...chunks, "gh"]);
        await read(end, end + 1);
        streams = [];

        assert.equal(await read(end, end + 1), "g");
        assert.deepStrictEqual(labels(), [`slice ${end}`]);
      });

      it("starts at a slice again when the file turned out to end there", async () => {
        await read(0, end);
        content = fakeFile(chunks);

        assert.equal(await read(end, end + 1), "");
        streams = [];

        assert.equal(await read(end, end + 1), "");
        assert.deepStrictEqual(labels(), [`slice ${end}`]);
      });

      it("tries the stream that replaces it once more", async () => {
        const files = [content, content, fakeFile([...chunks, "gh"])];
        reader = new DroppedFileReader(async () => files.shift());

        await read(0, end);
        assert.equal(await read(end, end + 9), "gh");
      });

      it("gives the error when the file still can't be read", async () => {
        await read(0, end);

        for (let i = 0; i < 2; i++) {
          const caught = await catchError(read(end, end + 9));
          assert.equal(caught?.name, "NotReadableError");
        }
      });

      it("gives the error in the read after the one that gave what was there", async () => {
        assert.equal((await reader.read(0, end + 9)).byteLength, end);

        const caught = await catchError(read(end, end + 9));
        assert.equal(caught?.name, "NotReadableError");
      });
    });

    it("gives the error at the end of a file that isn't about a deleted one", async () => {
      await read(0, 8);
      content = new DOMException("", "NotAllowedError");

      assert.equal(await catchError(read(8, 9)), content);
    });

    it("gives the error of a file that can't be opened", async () => {
      content = new DOMException("", "NotFoundError");

      assert.equal(await catchError(read(0, 1)), content);
    });

    it("gives an error at the end that isn't the browser's", async () => {
      await read(0, 8);
      content = new TypeError("my bug");

      assert.equal(await catchError(read(8, 9)), content);
    });
  });

  describe("check()", () => {
    const checkError = async (file) => {
      try {
        await DroppedFileReader.check(file);
      } catch (error) {
        return error;
      }

      return null;
    };

    it("reads only the first byte of a file", async () => {
      const ranges = [];

      await DroppedFileReader.check({
        size: 9,
        slice: (...range) => {
          ranges.push(range);

          return {arrayBuffer: async () => new ArrayBuffer(1)};
        },
      });

      assert.deepStrictEqual(ranges, [[0, 1]]);
    });

    it("gives the error of a deleted file with the size 0, as in Chrome", async () => {
      const error = new DOMException("", "NotFoundError");

      assert.equal(await checkError(fakeFile([], {error})), error);
    });

    it("reads one chunk of a file that was empty and grew, as in Firefox", async () => {
      const file = fakeFile(["abc", "def"], {size: 0});
      let isReadWhole = false;

      file.arrayBuffer = async () => {
        isReadWhole = true;
      };

      assert.isNull(await checkError(file));
      assert.isFalse(isReadWhole);
      assert.equal(streams[0].pullCount, 1);
      assert.isTrue(streams[0].isCancelled);
    });
  });

  describe("close()", () => {
    it("cancels the stream", async () => {
      await read(0, 1);
      reader.close();

      assert.isTrue(streams[0].isCancelled);
    });

    it("does nothing without a stream", () => {
      assert.doesNotThrow(() => reader.close());
    });
  });
});
