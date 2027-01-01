"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_Prim_Buffer from "../../../assets/js/erlang/prim_buffer.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/prim_buffer_test.exs
// Always update both together.

describe("Erlang_Prim_Buffer", () => {
  const copyingRead = Erlang_Prim_Buffer["copying_read/2"];
  const findByteIndex = Erlang_Prim_Buffer["find_byte_index/2"];
  const peekHead = Erlang_Prim_Buffer["peek_head/1"];
  const size = Erlang_Prim_Buffer["size/1"];
  const skip = Erlang_Prim_Buffer["skip/2"];
  const tryLock = Erlang_Prim_Buffer["try_lock/1"];
  const unlock = Erlang_Prim_Buffer["unlock/1"];
  const write = Erlang_Prim_Buffer["write/2"];

  const acquired = Type.atom("acquired");
  const busy = Type.atom("busy");
  const notFound = Type.atom("not_found");
  const ok = Type.atom("ok");

  // Large enough to be queued as chunks of their own.
  const largeA = "a".repeat(3_000);
  const largeB = "b".repeat(3_000);

  const invalidSizes = [
    Type.integer(-1),
    Type.integer(7),
    Type.integer(2n ** 65n),
    Type.float(1.0),
    Type.atom("abc"),
  ];

  let buffer;

  beforeEach(() => {
    buffer = Erlang_Prim_Buffer["new/0"]();
  });

  const writeTexts = (...texts) =>
    write(buffer, Type.list(texts.map((text) => Type.bitstring(text))));

  const assertSize = (expected) =>
    assert.deepStrictEqual(size(buffer), Type.integer(expected));

  const assertFound = (byte, expected) =>
    assertBoxedStrictEqual(
      findByteIndex(buffer, Type.integer(byte)),
      Type.tuple([ok, Type.integer(expected)]),
    );

  // Reads the whole buffer, and returns the byte size of each of its chunks.
  const takeChunkSizes = () => {
    const sizes = [];

    while (Type.integerToNumber(size(buffer)) > 0) {
      const byteCount = Bitstring.byteCount(peekHead(buffer));

      sizes.push(byteCount);
      skip(buffer, Type.integer(byteCount));
    }

    return sizes;
  };

  // Calls the function once, and fails unless it raises the error, with the function's own name and args
  // in the top frame, and no error_info.
  const assertRaises = (type, message, functionName, args) => {
    let error = null;

    try {
      Erlang_Prim_Buffer[`${functionName}/${args.length}`](...args);
    } catch (caught) {
      error = caught;
    }

    assert.isNotNull(error);

    assertBoxedError(
      () => {
        throw error;
      },
      type,
      message,
    );

    const [frame] = error.stacktrace;

    assert.strictEqual(frame.module, "prim_buffer");
    assert.strictEqual(frame.function, functionName);
    assert.deepStrictEqual(frame.arityOrArgs, Type.list(args));
    assert.isNull(frame.errorInfo);
  };

  const assertBadarg = (functionName, ...args) =>
    assertRaises("ArgumentError", "argument error", functionName, args);

  const testWrongRef = (functionName, ...otherArgs) => {
    it("raises ArgumentError if the first argument is not a reference of a buffer", () => {
      const refs = [
        Type.atom("abc"),
        ERTS.uniqueReference(),
        ERTS.registerNativeObject({}),
      ];

      for (const ref of refs) {
        assertBadarg(functionName, ref, ...otherArgs);
      }
    });
  };

  describe("copying_read/2", () => {
    it("reads from the front of the buffer", () => {
      writeTexts("abc", "def");

      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(2)),
        Type.bitstring("ab"),
      );

      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(4)),
        Type.bitstring("cdef"),
      );

      assertSize(0);
    });

    it("reads across chunks", () => {
      writeTexts("xyz");
      writeTexts(largeA, largeB);

      skip(buffer, Type.integer(1));

      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(3_003)),
        Type.bitstring(`yz${largeA}b`),
      );

      assertSize(2_999);
    });

    it("doesn't share the bytes of the chunk", () => {
      writeTexts(largeA);

      const binary = copyingRead(buffer, Type.integer(1));

      assert.strictEqual(Bitstring.toBytes(binary).buffer.byteLength, 1);
    });

    it("reads no bytes", () => {
      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(0)),
        Type.bitstring(""),
      );
    });

    it("raises ArgumentError and keeps the bytes if the size is not valid", () => {
      writeTexts("abcdef");

      for (const invalidSize of invalidSizes) {
        assertBadarg("copying_read", buffer, invalidSize);
      }

      assertSize(6);
    });

    testWrongRef("copying_read", Type.integer(0));
  });

  describe("find_byte_index/2", () => {
    it("finds the first occurrence", () => {
      writeTexts("abcabc");

      assertFound(0x61, 0);
      assertFound(0x63, 2);
    });

    it("finds a byte in a later chunk", () => {
      writeTexts("xyz");
      writeTexts(largeA, largeB);
      writeTexts("c");

      assertFound(0x62, 3_003);
      assertFound(0x63, 6_003);
    });

    it("counts from the current front of the buffer", () => {
      writeTexts("abcabc");
      skip(buffer, Type.integer(1));

      assertFound(0x61, 2);
    });

    it("returns :not_found if the byte isn't in the buffer", () => {
      assert.deepStrictEqual(
        findByteIndex(buffer, Type.integer(0x61)),
        notFound,
      );

      writeTexts("abc");

      assert.deepStrictEqual(findByteIndex(buffer, Type.integer(0)), notFound);

      assert.deepStrictEqual(
        findByteIndex(buffer, Type.integer(255)),
        notFound,
      );
    });

    it("raises ArgumentError if the second argument is not a byte", () => {
      const needles = [
        Type.integer(-1),
        Type.integer(256),
        Type.integer(2n ** 65n),
        Type.float(1.0),
        Type.atom("abc"),
      ];

      for (const needle of needles) {
        assertBadarg("find_byte_index", buffer, needle);
      }
    });

    testWrongRef("find_byte_index", Type.integer(0));
  });

  describe("new/0", () => {
    it("returns a reference of an empty buffer", () => {
      assert.isTrue(Type.isReference(buffer));
      assertSize(0);
    });

    it("returns a different buffer each time", () => {
      writeTexts("abc");

      assert.deepStrictEqual(
        size(Erlang_Prim_Buffer["new/0"]()),
        Type.integer(0),
      );
    });
  });

  describe("peek_head/1", () => {
    it("returns the first chunk and keeps it in the buffer", () => {
      writeTexts(largeA, largeB);

      assertBoxedStrictEqual(peekHead(buffer), Type.bitstring(largeA));
      assertSize(6_000);
    });

    it("returns what is left of the first chunk", () => {
      writeTexts(largeA, largeB);
      skip(buffer, Type.integer(2_999));

      assertBoxedStrictEqual(peekHead(buffer), Type.bitstring("a"));
    });

    it("returns small writes joined", () => {
      writeTexts("ab", "cd");
      writeTexts("ef");

      assertBoxedStrictEqual(peekHead(buffer), Type.bitstring("abcdef"));
    });

    it("isn't changed by a later write", () => {
      writeTexts("abc");
      const head = peekHead(buffer);
      writeTexts("def");

      assertBoxedStrictEqual(head, Type.bitstring("abc"));
    });

    it("raises ArgumentError if the buffer is empty", () => {
      assertBadarg("peek_head", buffer);
    });

    testWrongRef("peek_head");
  });

  describe("size/1", () => {
    it("returns the number of bytes left in the buffer", () => {
      writeTexts("abc", largeA);
      assertSize(3_003);

      writeTexts("de");
      assertSize(3_005);

      skip(buffer, Type.integer(3_004));
      assertSize(1);
    });

    testWrongRef("size");
  });

  describe("skip/2", () => {
    it("removes bytes across chunks", () => {
      writeTexts(largeA, largeB);

      assert.deepStrictEqual(skip(buffer, Type.integer(3_001)), ok);

      assertSize(2_999);
      assertFound(0x62, 0);
    });

    it("removes all the bytes", () => {
      writeTexts("abc");

      assert.deepStrictEqual(skip(buffer, Type.integer(3)), ok);

      assertSize(0);
    });

    it("removes no bytes", () => {
      writeTexts("abc");

      assert.deepStrictEqual(skip(buffer, Type.integer(0)), ok);

      assertSize(3);
    });

    it("raises ArgumentError and keeps the bytes if the size is not valid", () => {
      writeTexts("abcdef");

      for (const invalidSize of invalidSizes) {
        assertBadarg("skip", buffer, invalidSize);
      }

      assertSize(6);
    });

    testWrongRef("skip", Type.integer(0));
  });

  describe("try_lock/1", () => {
    it("locks a buffer that isn't locked", () => {
      assert.deepStrictEqual(tryLock(buffer), acquired);
    });

    it("returns :busy for a locked buffer", () => {
      tryLock(buffer);

      assert.deepStrictEqual(tryLock(buffer), busy);
    });

    testWrongRef("try_lock");
  });

  describe("unlock/1", () => {
    it("unlocks a locked buffer", () => {
      tryLock(buffer);

      assert.deepStrictEqual(unlock(buffer), ok);
      assert.deepStrictEqual(tryLock(buffer), acquired);
    });

    it("raises ErlangError if the buffer isn't locked", () => {
      assertRaises(
        "ErlangError",
        "Erlang error: :lock_order_violation",
        "unlock",
        [buffer],
      );
    });

    testWrongRef("unlock");
  });

  describe("write/2", () => {
    it("writes to the back of the buffer", () => {
      assert.deepStrictEqual(writeTexts("abc"), ok);
      assert.deepStrictEqual(writeTexts("", "def"), ok);

      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(6)),
        Type.bitstring("abcdef"),
      );
    });

    it("writes an empty list", () => {
      assert.deepStrictEqual(writeTexts(), ok);
      assertSize(0);
    });

    it("joins small writes up to 2047 bytes", () => {
      writeTexts("a".repeat(1_000));
      writeTexts("a".repeat(1_000), "a".repeat(47));
      writeTexts("a");

      assert.deepStrictEqual(takeChunkSizes(), [2_047, 1]);
    });

    it("keeps large writes apart, without the empty binaries", () => {
      writeTexts("a".repeat(1_100));
      writeTexts("a".repeat(1_000), "", "a".repeat(100));
      writeTexts("a");

      assert.deepStrictEqual(takeChunkSizes(), [1_100, 1_000, 100, 1]);
    });

    it("joins a write of less than 1024 bytes that doesn't fit with the later ones", () => {
      writeTexts("a".repeat(1_500));
      writeTexts("a".repeat(1_023));
      writeTexts("a".repeat(100));

      assert.deepStrictEqual(takeChunkSizes(), [1_500, 1_123]);
    });

    it("keeps a write of 1024 bytes that doesn't fit apart", () => {
      writeTexts("a".repeat(1_500));
      writeTexts("a".repeat(1_024));
      writeTexts("a".repeat(100));

      assert.deepStrictEqual(takeChunkSizes(), [1_500, 1_024, 100]);
    });

    it("writes long lists in batches of 64 binaries", () => {
      writeTexts(...Array(66).fill("a".repeat(40)));

      assert.deepStrictEqual(takeChunkSizes(), [...Array(64).fill(40), 80]);
    });

    it("writes a binary that starts inside a byte", () => {
      const source = Type.bitstring([1, 0, 1, 1, 0, 0, 0, 0, 1, 0, 1, 1]);

      write(buffer, Type.list([Bitstring.takeChunk(source, 1, 8)]));

      assertBoxedStrictEqual(
        copyingRead(buffer, Type.integer(1)),
        Bitstring.fromBytes([0b01100001]),
      );
    });

    it("raises ArgumentError and writes nothing if the second argument is not a list of binaries", () => {
      const binary = Type.bitstring("abc");

      const iovecs = [
        binary,
        Type.atom("abc"),
        Type.list([binary, Type.atom("abc")]),
        Type.list([binary, Type.list([binary])]),
        Type.list([binary, Type.bitstring([1, 0, 1])]),
        Type.improperList([binary, binary]),
      ];

      for (const iovec of iovecs) {
        assertBadarg("write", buffer, iovec);
      }

      assertSize(0);
    });

    it("keeps the batches written before the one with a wrong item", () => {
      const items = Array(64).fill(Type.bitstring("ab"));
      const atom = Type.atom("abc");

      assertBadarg("write", buffer, Type.list([...items, atom]));
      assertSize(128);

      assertBadarg("write", buffer, Type.improperList([...items, atom]));
      assertSize(128);
    });

    testWrongRef("write", Type.list());
  });
});
