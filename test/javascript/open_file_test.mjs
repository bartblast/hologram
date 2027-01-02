"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import OpenFile from "../../assets/js/open_file.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("OpenFile", () => {
  const MAX_POSITION = 2n ** 63n - 1n;

  const eof = Type.atom("eof");
  const info = Type.tuple([Type.atom("ok"), Type.atom("my_info")]);

  let calls, content, file;

  const binary = (text) =>
    Type.tuple([
      Type.atom("ok"),
      Bitstring.fromBytes(new TextEncoder().encode(text)),
    ]);

  const error = (reason) => Type.tuple([Type.atom("error"), Type.atom(reason)]);

  const position = (value) =>
    Type.tuple([Type.atom("ok"), Type.integer(value)]);

  beforeEach(() => {
    OpenFile.provideDeps({Bitstring, Type});

    calls = [];
    content = "abcdef";

    const read = (name) => async (from, to) => {
      calls.push([name, from, to]);

      return new TextEncoder().encode(content.slice(from, to)).buffer;
    };

    file = new OpenFile({
      close: () => calls.push(["close"]),
      error: (reason) => Object.assign(new Error(reason), {reason}),
      guard: async (operation) => {
        try {
          return await operation();
        } catch (thrown) {
          if (!thrown.reason) {
            throw thrown;
          }

          return error(thrown.reason);
        }
      },
      info: async () => info,
      read: read("read"),
      readAt: read("readAt"),
      size: async () => content.length,
    });
  });

  it("a closed file gives einval", async () => {
    assert.isFalse(file.isClosed);
    file.close();
    assert.isTrue(file.isClosed);

    assert.deepStrictEqual(await file.info(), error("einval"));
    assert.deepStrictEqual(await file.read(1n), error("einval"));
    assert.deepStrictEqual(await file.readAt(0n, 1n), error("einval"));
    assert.deepStrictEqual(await file.seek("bof", 0n), error("einval"));
    assert.deepStrictEqual(calls, [["close"]]);
  });

  it("info() gives what the file system does", async () => {
    assert.equal(await file.info(), info);
  });

  describe("read()", () => {
    it("reads the parts one after another", async () => {
      assert.deepStrictEqual(await file.read(4n), binary("abcd"));
      assert.deepStrictEqual(await file.read(4n), binary("ef"));
      assert.deepStrictEqual(await file.read(4n), eof);

      // The position is moved by what was read, not by what was asked for.
      assert.deepStrictEqual(calls, [
        ["read", 0, 4],
        ["read", 4, 8],
        ["read", 6, 10],
      ]);
    });

    it("gives what was added after the end", async () => {
      await file.read(9n);
      content = "abcdefgh";

      assert.deepStrictEqual(await file.read(9n), binary("gh"));
    });

    it("gives eof for no bytes", async () => {
      assert.deepStrictEqual(await file.read(0n), eof);
    });

    it("gives eof at the last position", async () => {
      await file.seek("bof", MAX_POSITION);

      assert.deepStrictEqual(await file.read(1n), eof);
    });
  });

  describe("readAt()", () => {
    it("leaves the position as it is", async () => {
      await file.read(1n);

      assert.deepStrictEqual(await file.readAt(3n, 2n), binary("de"));
      assert.deepStrictEqual(await file.readAt(5n, 2n), binary("f"));
      assert.deepStrictEqual(await file.read(1n), binary("b"));

      assert.deepStrictEqual(calls, [
        ["read", 0, 1],
        ["readAt", 3, 5],
        ["readAt", 5, 7],
        ["read", 1, 2],
      ]);
    });

    for (const [label, from, size, expected] of [
      ["no bytes", 1n, 0n, eof],
      ["the end", 6n, 1n, eof],
      ["the last position", MAX_POSITION, 2n, eof],
      ["a position before the start", -1n, 2n, error("einval")],
      ["a position after the last one", MAX_POSITION + 1n, 2n, error("einval")],
    ]) {
      it(label, async () => {
        assert.deepStrictEqual(await file.readAt(from, size), expected);
      });
    }
  });

  describe("seek()", () => {
    beforeEach(() => file.read(2n));

    for (const [origin, offset, expected] of [
      ["bof", 0n, 0n],
      ["bof", 3n, 3n],
      ["bof", 20n, 20n],
      ["bof", MAX_POSITION, MAX_POSITION],
      ["cur", 0n, 2n],
      ["cur", 1n, 3n],
      ["cur", -2n, 0n],
      ["eof", 0n, 6n],
      ["eof", -1n, 5n],
      ["eof", 5n, 11n],
    ]) {
      it(`${offset} from ${origin} moves to ${expected}`, async () => {
        assert.deepStrictEqual(
          await file.seek(origin, offset),
          position(expected),
        );

        assert.deepStrictEqual(await file.seek("cur", 0n), position(expected));
      });
    }

    for (const [origin, offset, reason] of [
      ["bof", -1n, "einval"],
      ["cur", -3n, "einval"],
      ["eof", -7n, "einval"],
      ["cur", MAX_POSITION, "eoverflow"],
      ["eof", MAX_POSITION, "eoverflow"],
    ]) {
      it(`${offset} from ${origin} gives ${reason} and doesn't move`, async () => {
        assert.deepStrictEqual(await file.seek(origin, offset), error(reason));
        assert.deepStrictEqual(await file.seek("cur", 0n), position(2n));
      });
    }

    it("the next read starts there", async () => {
      await file.seek("eof", -2n);

      assert.deepStrictEqual(await file.read(9n), binary("ef"));
    });
  });
});
