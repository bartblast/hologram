"use strict";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedStrictEqual,
  assertCallbackCantWaitError,
  asyncFunFixture,
  clauseFunFixture,
  waitingFunFixture,
  buildArgumentErrorMsg,
  buildMultiArgumentErrorMsg,
  buildCantWaitErrorMsg,
  callsInOrder,
  catchAsync,
  collectGarbage,
  contextFixture,
  countDecodeCalls,
  defineFunctionFixture,
  defineRuntimeGlobals,
  sinon,
  syncFunFixture,
} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Binary from "../../../assets/js/erlang/binary.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atomAbc = Type.atom("abc");

const integer0 = Type.integer(0);
const integer1 = Type.integer(1);
const integer3 = Type.integer(3);
const integer123 = Type.integer(123);

const bytesBasedBinary = Bitstring.fromBytes([5, 19, 72, 33]);
const bytesBasedEmptyBinary = Bitstring.fromBytes([]);
const textBasedEmptyBinary = Bitstring.fromText("");

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/ex_js_consistency/erlang/binary_test.exs
// Always update both together.

function binaryErrorFrame(functionName, args, cause = null) {
  const errorInfoData = [[Type.atom("module"), Type.atom("erl_stdlib_errors")]];

  if (cause !== null) {
    errorInfoData.push([Type.atom("cause"), Type.atom(cause)]);
  }

  return {
    module: "binary",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map(errorInfoData),
  };
}

describe("Erlang_Binary", () => {
  describe("at/2", () => {
    const at = Erlang_Binary["at/2"];

    it("returns first byte", () => {
      const result = at(bytesBasedBinary, integer0);
      assert.deepStrictEqual(result, Type.integer(5));
    });

    it("returns middle byte", () => {
      const result = at(bytesBasedBinary, integer1);
      assert.deepStrictEqual(result, Type.integer(19));
    });

    it("returns last byte", () => {
      const result = at(bytesBasedBinary, integer3);
      assert.deepStrictEqual(result, Type.integer(33));
    });

    it("raises ArgumentError when position is out of range", () => {
      const pos = Type.integer(4);

      assertBoxedError(
        () => at(bytesBasedBinary, pos),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError when subject is nil", () => {
      const subject = Type.nil();

      assertBoxedError(
        () => at(subject, integer0),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError when bitstring is not a binary", () => {
      const subject = Type.bitstring([1, 0, 1]);

      assertBoxedError(
        () => at(subject, integer0),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError when position is nil", () => {
      const pos = Type.nil();

      assertBoxedError(
        () => at(bytesBasedBinary, pos),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError when position is negative", () => {
      const pos = Type.integer(-1);

      assertBoxedError(
        () => at(bytesBasedBinary, pos),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        at(atomAbc, integer0);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("at", Type.list([atomAbc, integer0])),
      ]);
    });

    it("error frame carries args and error_info for an out-of-range position", () => {
      const subject = Type.bitstring("abc");

      let caught;

      try {
        at(subject, Type.integer(10));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("at", Type.list([subject, Type.integer(10)])),
      ]);
    });
  });

  describe("compile_pattern/1", () => {
    const compilePattern = Erlang_Binary["compile_pattern/1"];

    const patternHello = Type.bitstring("Hello"); // [72, 101, 108, 108, 111]
    const patternHe = Type.bitstring("He"); // [72, 101]
    const patternLlo = Type.bitstring("llo"); // [108, 108, 111]

    describe("with valid input", () => {
      it("single binary pattern returns Boyer-Moore compiled pattern tuple", () => {
        const result = compilePattern(patternHello);

        assert.isTrue(Type.isCompiledPattern(result));
        assert.equal(Type.atomToString(Type.tupleGet(result, 0)), "bm");
      });

      it("list of binary patterns returns Aho-Corasick compiled pattern tuple", () => {
        const patternList = Type.list([patternHe, patternLlo]);
        const result = compilePattern(patternList);

        assert.isTrue(Type.isCompiledPattern(result));
        assert.equal(Type.atomToString(Type.tupleGet(result, 0)), "ac");
      });

      it("list with single element returns Boyer-Moore compiled pattern tuple", () => {
        const oneItemList = Type.list([patternHello]);
        const result = compilePattern(oneItemList);

        assert.isTrue(Type.isCompiledPattern(result));
        assert.equal(Type.atomToString(Type.tupleGet(result, 0)), "bm");
      });
    });

    describe("errors with direct pattern", () => {
      it("raises ArgumentError when pattern is not bitstring", () => {
        assertBoxedError(
          () => compilePattern(Type.integer(1)),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is non-binary bitstring", () => {
        assertBoxedError(
          () => compilePattern(Type.bitstring([1, 0, 1])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is empty binary", () => {
        assertBoxedError(
          () => compilePattern(Type.bitstring("")),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is empty list", () => {
        assertBoxedError(
          () => compilePattern(Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is improper list", () => {
        assertBoxedError(
          () =>
            compilePattern(
              Type.improperList([patternHello, Bitstring.fromText("World")]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });
    });

    describe("errors with list containing invalid item", () => {
      it("raises ArgumentError when pattern is list containing non-bitstring", () => {
        assertBoxedError(
          () => compilePattern(Type.list([patternHello, Type.integer(1)])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list containing non-binary bitstring", () => {
        assertBoxedError(
          () =>
            compilePattern(
              Type.list([patternHello, Type.bitstring([1, 0, 1])]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list containing empty binary", () => {
        assertBoxedError(
          () => compilePattern(Type.list([patternHello, Type.bitstring("")])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list containing empty list", () => {
        assertBoxedError(
          () => compilePattern(Type.list([patternHello, Type.list()])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a valid pattern"),
        );
      });
    });

    describe("client-only behaviour", () => {
      it("stores badShift in binaryPatternRegistry for BM pattern", () => {
        const result = compilePattern(patternHello);
        const ref = Type.tupleGet(result, 1);
        const saved = ERTS.binaryPatternRegistry.get(ref);

        // Spot check: 'G' (71) not in pattern, 'H' (72) is at index 0 of 5-char pattern
        assert.equal(saved.badShift["71"], -1);
        assert.equal(saved.badShift["72"], 4);
      });

      it("stores rootNode in binaryPatternRegistry for AC pattern", () => {
        const patternList = Type.list([patternHe, patternLlo]);
        const result = compilePattern(patternList);
        const ref = Type.tupleGet(result, 1);
        const saved = ERTS.binaryPatternRegistry.get(ref);

        // Root has children for 'H' (72) and 'l' (108)
        assert.deepEqual(Array.from(saved.rootNode.children.keys()), [72, 108]);
      });

      it("releases the compiled patterns that are no longer in memory", async () => {
        ERTS.binaryPatternRegistry.clear();
        const heldPattern = compilePattern(patternLlo);

        (() => {
          for (let i = 0; i < 100; i++) {
            compilePattern(patternHello);
            compilePattern(Type.list([patternHe, patternLlo]));
          }
        })();

        await collectGarbage();

        assert.equal(ERTS.binaryPatternRegistry.size, 1);

        assert.deepStrictEqual(
          Erlang_Binary["match/2"](patternHello, heldPattern),
          Type.tuple([Type.integer(2), Type.integer(3)]),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      const pattern = Type.bitstring("");

      let caught;

      try {
        Erlang_Binary["compile_pattern/1"](pattern);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("compile_pattern", Type.list([pattern])),
      ]);
    });
  });

  describe("copy/1", () => {
    const testedFun = Erlang_Binary["copy/1"];

    it("text", () => {
      const result = testedFun(Bitstring.fromText("hello"));

      assertBoxedStrictEqual(result, Bitstring.fromText("hello"));
    });

    it("empty binary", () => {
      const result = testedFun(textBasedEmptyBinary);

      assertBoxedStrictEqual(result, textBasedEmptyBinary);
    });

    it("binary that isn't valid UTF-8", () => {
      const result = testedFun(Bitstring.fromBytes([255]));

      assertBoxedStrictEqual(result, Bitstring.fromBytes([255]));
    });

    it("part of a larger binary", () => {
      const part = Bitstring.takeChunk(Bitstring.fromText("abcde"), 8, 24);
      const result = testedFun(part);

      assertBoxedStrictEqual(result, Bitstring.fromText("bcd"));
    });

    it("part that starts mid-byte", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const result = testedFun(Bitstring.takeChunk(whole, 3, 16));

      assertBoxedStrictEqual(result, Bitstring.fromBytes([248, 8]));
    });

    it("raises ArgumentError if the argument is not a bitstring", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => testedFun(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("copy", Type.list([atomAbc])),
      ]);
    });

    describe("client-only behaviour", () => {
      const partOfLargerBinary = () =>
        Bitstring.takeChunk(Bitstring.fromText("abcde"), 8, 24);

      const assertOwnCopy = (subject) => {
        const result = testedFun(subject);

        assert.notStrictEqual(result, subject);
        assert.equal(Bitstring.toText(result), "bcd");

        const resultBytes = Bitstring.toBytes(result);

        assert.notStrictEqual(
          resultBytes.buffer,
          Bitstring.toBytes(subject).buffer,
        );
        assert.equal(resultBytes.buffer.byteLength, 3);
      };

      it("gives a different term for a text-based binary", () => {
        const subject = Bitstring.fromText("hello");
        const result = testedFun(subject);

        assert.notStrictEqual(result, subject);
        assertBoxedStrictEqual(result, subject);
      });

      it("gives a part of a larger binary its own buffer, text not decoded", () => {
        assertOwnCopy(partOfLargerBinary());
      });

      it("gives a part of a larger binary its own buffer, text already decoded", () => {
        const subject = partOfLargerBinary();
        Bitstring.maybeSetTextFromBytes(subject);

        assertOwnCopy(subject);
      });

      it("replaces a lone surrogate in the subject's text with U+FFFD", () => {
        const result = testedFun(Bitstring.fromText("a\ud800"));

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });

      // Firefox throws this plain string for a buffer it can't allocate.
      it("raises SystemLimitError if the engine can't allocate the copy", () => {
        const subject = Bitstring.fromBytes(new Uint8Array(1000).fill(255));
        const realSlice = Uint8Array.prototype.slice;

        const stub = sinon
          .stub(Uint8Array.prototype, "slice")
          .callsFake(function (...args) {
            if (this.length === 1000) throw "out of memory";

            return realSlice.apply(this, args);
          });

        try {
          assertBoxedError(
            () => testedFun(subject),
            "SystemLimitError",
            "a system limit has been reached",
          );
        } finally {
          stub.restore();
        }
      });
    });
  });

  describe("copy/2", () => {
    const testedFun = Erlang_Binary["copy/2"];

    describe("text-based", () => {
      describe("empty binary", () => {
        it("zero times", () => {
          const result = testedFun(textBasedEmptyBinary, integer0);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("one time", () => {
          const result = testedFun(textBasedEmptyBinary, integer1);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("multiple times", () => {
          const result = testedFun(textBasedEmptyBinary, integer3);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });
      });

      describe("non-empty binary", () => {
        const subject = Bitstring.fromText("hello");

        it("zero times", () => {
          const result = testedFun(subject, integer0);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("one time", () => {
          const result = testedFun(subject, integer1);

          assertBoxedStrictEqual(result, subject);
        });

        it("multiple times", () => {
          const result = testedFun(subject, integer3);
          const expected = Bitstring.fromText("hellohellohello");

          assertBoxedStrictEqual(result, expected);
        });
      });
    });

    // Client-only, Elixir can't build a string holding a lone surrogate
    it("doesn't join the halves of a surrogate pair at the end and the start of the text", () => {
      const subject = Bitstring.fromText("\uDE00a\uD83D");
      const result = testedFun(subject, Type.integer(2));

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        new Uint8Array([
          0xef, 0xbf, 0xbd, 97, 0xef, 0xbf, 0xbd, 0xef, 0xbf, 0xbd, 97, 0xef,
          0xbf, 0xbd,
        ]),
      );
    });

    describe("bytes-based", () => {
      describe("empty binary", () => {
        it("zero times", () => {
          const result = testedFun(bytesBasedEmptyBinary, integer0);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("one time", () => {
          const result = testedFun(bytesBasedEmptyBinary, integer1);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("multiple times", () => {
          const result = testedFun(bytesBasedEmptyBinary, integer3);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });
      });

      describe("non-empty binary", () => {
        const subject = Bitstring.fromBytes([65, 66, 67]);

        it("zero times", () => {
          const result = testedFun(subject, integer0);

          assertBoxedStrictEqual(result, textBasedEmptyBinary);
        });

        it("one time", () => {
          const result = testedFun(subject, integer1);

          assertBoxedStrictEqual(result, subject);
        });

        it("multiple times", () => {
          const result = testedFun(subject, integer3);

          const expected = Bitstring.fromBytes([
            65, 66, 67, 65, 66, 67, 65, 66, 67,
          ]);

          assertBoxedStrictEqual(result, expected);
        });
      });

      describe("binary that isn't valid UTF-8, text already read", () => {
        it("multiple times", () => {
          const subject = Bitstring.fromBytes([255, 254]);
          Bitstring.maybeSetTextFromBytes(subject);
          assert.isFalse(Bitstring.toText(subject));

          const result = testedFun(subject, Type.integer(2));
          const expected = Bitstring.fromBytes([255, 254, 255, 254]);

          assertBoxedStrictEqual(result, expected);
        });
      });
    });

    it("empty binary, the largest count", () => {
      const result = testedFun(
        textBasedEmptyBinary,
        Type.integer(2n ** 64n - 1n),
      );

      assertBoxedStrictEqual(result, textBasedEmptyBinary);
    });

    describe("invalid arguments", () => {
      const subject = Type.bitstring("hello");

      it("raises ArgumentError if the first argument is not a bitstring", () => {
        assertBoxedError(
          () => testedFun(atomAbc, integer3),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if the first argument is a non-binary bitstring", () => {
        assertBoxedError(
          () => testedFun(Type.bitstring([1, 0, 1]), integer3),
          "ArgumentError",
          buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
        );
      });

      it("raises ArgumentError if the second argument is not an integer", () => {
        assertBoxedError(
          () => testedFun(subject, atomAbc),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer"),
        );
      });

      it("raises ArgumentError if count is negative", () => {
        const count = Type.integer(-1);

        assertBoxedError(
          () => testedFun(subject, count),
          "ArgumentError",
          buildArgumentErrorMsg(2, "out of range"),
        );
      });

      it("raises ArgumentError if count doesn't fit in 64 bits", () => {
        assertBoxedError(
          () => testedFun(Bitstring.fromText("a"), Type.integer(2n ** 64n)),
          "ArgumentError",
          "argument error",
        );
      });

      it("raises ArgumentError if count doesn't fit in 64 bits and the binary is empty", () => {
        assertBoxedError(
          () => testedFun(textBasedEmptyBinary, Type.integer(2n ** 64n)),
          "ArgumentError",
          "argument error",
        );
      });

      it("raises SystemLimitError if the result is too large, text-based", () => {
        assertBoxedError(
          () => testedFun(Bitstring.fromText("ab"), Type.integer(2n ** 61n)),
          "SystemLimitError",
          "a system limit has been reached",
        );
      });

      it("raises SystemLimitError if the result is too large, bytes-based", () => {
        assertBoxedError(
          () =>
            testedFun(Bitstring.fromBytes([255, 254]), Type.integer(2n ** 61n)),
          "SystemLimitError",
          "a system limit has been reached",
        );
      });
    });

    describe("client-only behaviour", () => {
      const partOfLargerBinary = () =>
        Bitstring.fromBytes(
          new Uint8Array([97, 98, 99, 100, 101]).subarray(1, 4),
        );

      const assertOwnCopy = (subject) => {
        const result = testedFun(subject, integer1);

        assert.notStrictEqual(result, subject);
        assert.equal(Bitstring.toText(result), "bcd");

        const resultBytes = Bitstring.toBytes(result);

        assert.notStrictEqual(
          resultBytes.buffer,
          Bitstring.toBytes(subject).buffer,
        );
        assert.equal(resultBytes.buffer.byteLength, 3);
      };

      it("one time gives a different term for a text-based binary", () => {
        const subject = Bitstring.fromText("hello");
        const result = testedFun(subject, integer1);

        assert.notStrictEqual(result, subject);
        assertBoxedStrictEqual(result, subject);
      });

      it("one time gives a part of a larger binary its own buffer, text not decoded", () => {
        assertOwnCopy(partOfLargerBinary());
      });

      it("one time gives a part of a larger binary its own buffer, text already decoded", () => {
        const subject = partOfLargerBinary();
        Bitstring.maybeSetTextFromBytes(subject);

        assertOwnCopy(subject);
      });

      it("one time replaces a lone surrogate in the subject's text with U+FFFD", () => {
        const result = testedFun(Bitstring.fromText("a\ud800"), integer1);

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });

      // Firefox throws this plain string for a buffer it can't allocate.
      it("raises SystemLimitError if the engine throws a string for a buffer it can't allocate, count above 1", () => {
        const subject = Bitstring.fromBytes([255, 254]);
        const RealUint8Array = globalThis.Uint8Array;

        const stub = sinon.stub(globalThis, "Uint8Array").callsFake(function (
          ...args
        ) {
          if (args[0] === 2000) throw "out of memory";

          return new RealUint8Array(...args);
        });

        try {
          assertBoxedError(
            () => testedFun(subject, Type.integer(1000)),
            "SystemLimitError",
            "a system limit has been reached",
          );
        } finally {
          stub.restore();
        }
      });

      // Firefox throws this plain string for a buffer it can't allocate.
      it("raises SystemLimitError if the engine can't allocate the copy, count 1", () => {
        const subject = Bitstring.fromBytes(new Uint8Array(1000).fill(255));
        const realSlice = Uint8Array.prototype.slice;

        const stub = sinon
          .stub(Uint8Array.prototype, "slice")
          .callsFake(function (...args) {
            if (this.length === 1000) throw "out of memory";

            return realSlice.apply(this, args);
          });

        try {
          assertBoxedError(
            () => testedFun(subject, Type.integer(1)),
            "SystemLimitError",
            "a system limit has been reached",
          );
        } finally {
          stub.restore();
        }
      });
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc, Type.integer(-1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("copy", Type.list([atomAbc, Type.integer(-1)])),
      ]);
    });
  });

  describe("decode_unsigned/1", () => {
    const testedFun = Erlang_Binary["decode_unsigned/1"];

    it("empty binary", () => {
      const result = testedFun(textBasedEmptyBinary);

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("single byte", () => {
      const result = testedFun(Bitstring.fromBytes([255]));

      assert.deepStrictEqual(result, Type.integer(255));
    });

    it("leading zeros", () => {
      const result = testedFun(Bitstring.fromBytes([0, 0, 1]));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("several bytes", () => {
      const result = testedFun(Bitstring.fromBytes([2, 3, 4]));

      assert.deepStrictEqual(result, Type.integer(131844));
    });

    it("all zeros", () => {
      const result = testedFun(Bitstring.fromBytes([0, 0, 0]));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("big integer", () => {
      const result = testedFun(
        Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 8, 9]),
      );

      assert.deepStrictEqual(result, Type.integer(18591708106338011145n));
    });

    it("ten zeros and a one", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("2^53 - 1", () => {
      const result = testedFun(
        Bitstring.fromBytes([31, 255, 255, 255, 255, 255, 255]),
      );

      assert.deepStrictEqual(result, Type.integer(9007199254740991));
    });

    it("2^53", () => {
      const result = testedFun(Bitstring.fromBytes([32, 0, 0, 0, 0, 0, 0]));

      assert.deepStrictEqual(result, Type.integer(9007199254740992n));
    });

    it("part that starts mid-byte", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const part = Bitstring.takeChunk(whole, 3, 16);

      assert.deepStrictEqual(testedFun(part), Type.integer(63496));
    });

    it("raises ArgumentError if the argument is not a bitstring", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => testedFun(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("decode_unsigned", Type.list([atomAbc])),
      ]);
    });
  });

  describe("decode_unsigned/2", () => {
    const testedFun = Erlang_Binary["decode_unsigned/2"];

    it("empty binary, big", () => {
      const result = testedFun(textBasedEmptyBinary, Type.atom("big"));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("empty binary, little", () => {
      const result = testedFun(textBasedEmptyBinary, Type.atom("little"));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("single byte, big", () => {
      const result = testedFun(Bitstring.fromBytes([255]), Type.atom("big"));

      assert.deepStrictEqual(result, Type.integer(255));
    });

    it("single byte, little", () => {
      const result = testedFun(Bitstring.fromBytes([255]), Type.atom("little"));

      assert.deepStrictEqual(result, Type.integer(255));
    });

    it("leading zeros, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 1]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("leading zeros, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 1]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(65536));
    });

    it("several bytes, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([2, 3, 4]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(131844));
    });

    it("several bytes, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([2, 3, 4]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(262914));
    });

    it("all zeros, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("all zeros, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("big integer, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 8, 9]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(18591708106338011145n));
    });

    it("big integer, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 8, 9]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(166599134359138271745n));
    });

    it("ten zeros and a one, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("ten zeros and a one, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(1208925819614629174706176n));
    });

    it("2^53 - 1, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([31, 255, 255, 255, 255, 255, 255]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(9007199254740991));
    });

    it("2^53 - 1, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([255, 255, 255, 255, 255, 255, 31]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(9007199254740991));
    });

    it("2^53, big", () => {
      const result = testedFun(
        Bitstring.fromBytes([32, 0, 0, 0, 0, 0, 0]),
        Type.atom("big"),
      );

      assert.deepStrictEqual(result, Type.integer(9007199254740992n));
    });

    it("2^53, little", () => {
      const result = testedFun(
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 32]),
        Type.atom("little"),
      );

      assert.deepStrictEqual(result, Type.integer(9007199254740992n));
    });

    it("part that starts mid-byte, big", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const part = Bitstring.takeChunk(whole, 3, 16);

      assert.deepStrictEqual(
        testedFun(part, Type.atom("big")),
        Type.integer(63496),
      );
    });

    it("part that starts mid-byte, little", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const part = Bitstring.takeChunk(whole, 3, 16);

      assert.deepStrictEqual(
        testedFun(part, Type.atom("little")),
        Type.integer(2296),
      );
    });

    it("raises ArgumentError if the first argument is not a bitstring", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the first argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => testedFun(Type.bitstring([1, 0, 1]), Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError if the endianness is an unknown atom", () => {
      assertBoxedError(
        () => testedFun(Bitstring.fromText("a"), atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "must be 'big' or 'little'"),
      );
    });

    it("raises ArgumentError if the endianness is not an atom", () => {
      assertBoxedError(
        () => testedFun(Bitstring.fromText("a"), Bitstring.fromText("big")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "must be 'big' or 'little'"),
      );
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => testedFun(atomAbc, atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a binary"],
          [2, "must be 'big' or 'little'"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc, Type.atom("big"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "decode_unsigned",
          Type.list([atomAbc, Type.atom("big")]),
        ),
      ]);
    });
  });

  describe("encode_unsigned/1", () => {
    const testedFun = Erlang_Binary["encode_unsigned/1"];

    it("zero", () => {
      const result = testedFun(Type.integer(0));

      assert.deepStrictEqual(result, Bitstring.fromBytes([0]));
    });

    it("one", () => {
      const result = testedFun(Type.integer(1));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1]));
    });

    it("largest single byte", () => {
      const result = testedFun(Type.integer(255));

      assert.deepStrictEqual(result, Bitstring.fromBytes([255]));
    });

    it("smallest two bytes", () => {
      const result = testedFun(Type.integer(256));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 0]));
    });

    it("trailing zero bytes", () => {
      const result = testedFun(Type.integer(65536));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 0, 0]));
    });

    it("2^53 - 1", () => {
      const result = testedFun(Type.integer(9007199254740991));

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([31, 255, 255, 255, 255, 255, 255]),
      );
    });

    it("2^53", () => {
      const result = testedFun(Type.integer(9007199254740992n));

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([32, 0, 0, 0, 0, 0, 0]),
      );
    });

    it("2^70 + 5", () => {
      const result = testedFun(Type.integer(1180591620717411303429n));

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([64, 0, 0, 0, 0, 0, 0, 0, 5]),
      );
    });

    it("raises ArgumentError if the argument is negative", () => {
      assertBoxedError(
        () => testedFun(Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the argument is a negative big integer", () => {
      assertBoxedError(
        () => testedFun(Type.integer(-1180591620717411303429n)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the argument is an atom", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("encode_unsigned", Type.list([atomAbc])),
      ]);
    });
  });

  describe("encode_unsigned/2", () => {
    const testedFun = Erlang_Binary["encode_unsigned/2"];

    it("zero, big", () => {
      const result = testedFun(Type.integer(0), Type.atom("big"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([0]));
    });

    it("zero, little", () => {
      const result = testedFun(Type.integer(0), Type.atom("little"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([0]));
    });

    it("one, big", () => {
      const result = testedFun(Type.integer(1), Type.atom("big"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1]));
    });

    it("one, little", () => {
      const result = testedFun(Type.integer(1), Type.atom("little"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1]));
    });

    it("largest single byte, big", () => {
      const result = testedFun(Type.integer(255), Type.atom("big"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([255]));
    });

    it("largest single byte, little", () => {
      const result = testedFun(Type.integer(255), Type.atom("little"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([255]));
    });

    it("smallest two bytes, big", () => {
      const result = testedFun(Type.integer(256), Type.atom("big"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 0]));
    });

    it("smallest two bytes, little", () => {
      const result = testedFun(Type.integer(256), Type.atom("little"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([0, 1]));
    });

    it("trailing zero bytes, big", () => {
      const result = testedFun(Type.integer(65536), Type.atom("big"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 0, 0]));
    });

    it("trailing zero bytes, little", () => {
      const result = testedFun(Type.integer(65536), Type.atom("little"));

      assert.deepStrictEqual(result, Bitstring.fromBytes([0, 0, 1]));
    });

    it("2^53 - 1, big", () => {
      const result = testedFun(
        Type.integer(9007199254740991),
        Type.atom("big"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([31, 255, 255, 255, 255, 255, 255]),
      );
    });

    it("2^53 - 1, little", () => {
      const result = testedFun(
        Type.integer(9007199254740991),
        Type.atom("little"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([255, 255, 255, 255, 255, 255, 31]),
      );
    });

    it("2^53, big", () => {
      const result = testedFun(
        Type.integer(9007199254740992n),
        Type.atom("big"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([32, 0, 0, 0, 0, 0, 0]),
      );
    });

    it("2^53, little", () => {
      const result = testedFun(
        Type.integer(9007199254740992n),
        Type.atom("little"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([0, 0, 0, 0, 0, 0, 32]),
      );
    });

    it("2^70 + 5, big", () => {
      const result = testedFun(
        Type.integer(1180591620717411303429n),
        Type.atom("big"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([64, 0, 0, 0, 0, 0, 0, 0, 5]),
      );
    });

    it("2^70 + 5, little", () => {
      const result = testedFun(
        Type.integer(1180591620717411303429n),
        Type.atom("little"),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([5, 0, 0, 0, 0, 0, 0, 0, 64]),
      );
    });

    it("raises ArgumentError if the first argument is negative", () => {
      assertBoxedError(
        () => testedFun(Type.integer(-1), Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the first argument is a negative big integer", () => {
      assertBoxedError(
        () =>
          testedFun(Type.integer(-1180591620717411303429n), Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the first argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0), Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the first argument is an atom", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.atom("big")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the endianness is an unknown atom", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "must be 'big' or 'little'"),
      );
    });

    it("raises ArgumentError if the endianness is not an atom", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Bitstring.fromText("big")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "must be 'big' or 'little'"),
      );
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => testedFun(Type.integer(-1), atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "out of range"],
          [2, "must be 'big' or 'little'"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc, Type.atom("big"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "encode_unsigned",
          Type.list([atomAbc, Type.atom("big")]),
        ),
      ]);
    });
  });

  describe("first/1", () => {
    const first = Erlang_Binary["first/1"];

    it("returns first byte of a single-byte binary", () => {
      const subject = Bitstring.fromBytes([42]);
      const result = first(subject);

      assert.deepStrictEqual(result, Type.integer(42));
    });

    it("returns first byte of a multi-byte binary", () => {
      const subject = Bitstring.fromBytes([5, 4, 3]);
      const result = first(subject);

      assert.deepStrictEqual(result, Type.integer(5));
    });

    it("returns first byte of a text-based binary", () => {
      const subject = Bitstring.fromText("ELIXIR");
      const result = first(subject);

      assert.deepStrictEqual(result, Type.integer(69));
    });

    it("returns first byte of UTF-8 multi-byte character", () => {
      const subject = Bitstring.fromText("é");
      const result = first(subject);

      assert.deepStrictEqual(result, Type.integer(195));
    });

    it("raises ArgumentError if subject is not a bitstring", () => {
      assertBoxedError(
        () => first(integer123),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if subject is a non-binary bitstring", () => {
      assertBoxedError(
        () => first(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError if subject is an empty binary", () => {
      assertBoxedError(
        () => first(Type.bitstring([])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "a zero-sized binary is not allowed"),
      );
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("");

      let caught;

      try {
        first(subject);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("first", Type.list([subject])),
      ]);
    });
  });

  describe("last/1", () => {
    const testedFun = Erlang_Binary["last/1"];

    it("returns last byte of a single-byte binary", () => {
      const subject = Bitstring.fromBytes([42]);
      const result = testedFun(subject);

      assert.deepStrictEqual(result, Type.integer(42));
    });

    it("returns last byte of a multi-byte binary", () => {
      const result = testedFun(bytesBasedBinary);

      assert.deepStrictEqual(result, Type.integer(33));
    });

    it("returns last byte of a text-based binary", () => {
      const subject = Bitstring.fromText("ELIXIR");
      const result = testedFun(subject);

      assert.deepStrictEqual(result, Type.integer(82));
    });

    it("returns last byte of UTF-8 multi-byte character", () => {
      const subject = Bitstring.fromText("é");
      const result = testedFun(subject);

      assert.deepStrictEqual(result, Type.integer(169));
    });

    it("raises ArgumentError if subject is not a bitstring", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if subject is a non-binary bitstring", () => {
      assertBoxedError(
        () => testedFun(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError if subject is an empty binary", () => {
      assertBoxedError(
        () => testedFun(textBasedEmptyBinary),
        "ArgumentError",
        buildArgumentErrorMsg(1, "a zero-sized binary is not allowed"),
      );
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("");

      let caught;

      try {
        testedFun(subject);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("last", Type.list([subject])),
      ]);
    });
  });

  describe("list_to_bin/1", () => {
    const list_to_bin = Erlang_Binary["list_to_bin/1"];

    it("returns an empty binary for an empty list", () => {
      const result = list_to_bin(Type.list());

      assertBoxedStrictEqual(result, textBasedEmptyBinary);
    });

    it("returns the binary of a list with one binary", () => {
      const result = list_to_bin(Type.list([Type.bitstring("abc")]));

      assertBoxedStrictEqual(result, Bitstring.fromText("abc"));
    });

    it("joins binaries, bytes and nested lists", () => {
      const result = list_to_bin(
        Type.list([
          Type.bitstring("a"),
          Type.integer(98),
          Type.improperList([Type.integer(99), Type.bitstring("d")]),
        ]),
      );

      assertBoxedStrictEqual(result, Bitstring.fromText("abcd"));
    });

    it("joins an improper list with a binary tail", () => {
      const result = list_to_bin(
        Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
      );

      assertBoxedStrictEqual(result, Bitstring.fromText("ab"));
    });

    it("joins bytes that aren't valid UTF-8", () => {
      const result = list_to_bin(
        Type.list([Type.integer(255), Bitstring.fromBytes([254, 253])]),
      );

      assertBoxedStrictEqual(result, Bitstring.fromBytes([255, 254, 253]));
    });

    it("raises ArgumentError when the argument is an empty binary", () => {
      assertBoxedError(
        () => list_to_bin(Type.bitstring("")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the argument is a binary", () => {
      assertBoxedError(
        () => list_to_bin(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the argument is an atom", () => {
      assertBoxedError(
        () => list_to_bin(Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the list contains an integer greater than 255", () => {
      assertBoxedError(
        () => list_to_bin(Type.list([Type.integer(256)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the list contains a negative integer", () => {
      assertBoxedError(
        () => list_to_bin(Type.list([Type.integer(-1)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when an improper list has an integer tail", () => {
      assertBoxedError(
        () =>
          list_to_bin(Type.improperList([Type.integer(1), Type.integer(2)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the list contains an atom", () => {
      assertBoxedError(
        () => list_to_bin(Type.list([Type.atom("a")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError when the list contains a bitstring", () => {
      assertBoxedError(
        () => list_to_bin(Type.list([Type.bitstring([0, 0, 1])])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("error frame carries args and error_info", () => {
      const ioList = Type.list([Type.atom("a")]);

      let caught;

      try {
        list_to_bin(ioList);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("list_to_bin", Type.list([ioList])),
      ]);
    });

    describe("client-only behaviour", () => {
      it("replaces a lone surrogate with U+FFFD in the text of a list's only binary", () => {
        const result = list_to_bin(Type.list([Bitstring.fromText("a\ud800")]));

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  describe("longest_common_prefix/1", () => {
    const longest_common_prefix = Erlang_Binary["longest_common_prefix/1"];

    it("returns 0 for one empty binary", () => {
      const result = longest_common_prefix(Type.list([Type.bitstring("")]));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns the byte size of the only binary", () => {
      const result = longest_common_prefix(Type.list([Type.bitstring("abc")]));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("binaries that differ only in the last byte", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring("abc"), Type.bitstring("abd")]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("binaries that differ only in the first byte", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring("xbc"), Type.bitstring("abc")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns 0 when one of the binaries is empty", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring(""), Type.bitstring("a")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("the first binary is at both ends of the second one", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring("abc"), Type.bitstring("abcabc")]),
      );

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("the first binary is only at the end of the second one", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring("abc"), Type.bitstring("bcabc")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("keeps the shortest match when the last binary has it", () => {
      const result = longest_common_prefix(
        Type.list([
          Type.bitstring("abcd"),
          Type.bitstring("abcx"),
          Type.bitstring("abyy"),
        ]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("keeps the shortest match when a middle binary has it", () => {
      const result = longest_common_prefix(
        Type.list([
          Type.bitstring("abcd"),
          Type.bitstring("abyy"),
          Type.bitstring("abcx"),
        ]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("counts bytes, not characters", () => {
      const result = longest_common_prefix(
        Type.list([Type.bitstring("é"), Type.bitstring("è")]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("part that starts mid-byte", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const part = Bitstring.takeChunk(whole, 3, 16);

      const result = longest_common_prefix(
        Type.list([part, Bitstring.fromBytes([248, 9])]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("raises ArgumentError when the list is empty", () => {
      assertBoxedError(
        () => longest_common_prefix(Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list is improper", () => {
      assertBoxedError(
        () =>
          longest_common_prefix(
            Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains an atom", () => {
      assertBoxedError(
        () =>
          longest_common_prefix(
            Type.list([Type.bitstring("a"), Type.atom("b")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains an atom after an empty binary", () => {
      assertBoxedError(
        () =>
          longest_common_prefix(
            Type.list([Type.bitstring(""), Type.atom("a")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains a bitstring", () => {
      assertBoxedError(
        () =>
          longest_common_prefix(
            Type.list([Type.bitstring("a"), Type.bitstring([0, 0, 1])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains a nested list", () => {
      assertBoxedError(
        () =>
          longest_common_prefix(
            Type.list([Type.bitstring("a"), Type.list([Type.bitstring("b")])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the argument is a binary", () => {
      assertBoxedError(
        () => longest_common_prefix(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the argument is an atom", () => {
      assertBoxedError(
        () => longest_common_prefix(Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("error frame carries args and error_info", () => {
      const binaries = Type.list([Type.atom("a")]);

      let caught;

      try {
        longest_common_prefix(binaries);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("longest_common_prefix", Type.list([binaries])),
      ]);
    });
  });

  describe("longest_common_suffix/1", () => {
    const longest_common_suffix = Erlang_Binary["longest_common_suffix/1"];

    it("returns 0 for one empty binary", () => {
      const result = longest_common_suffix(Type.list([Type.bitstring("")]));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns the byte size of the only binary", () => {
      const result = longest_common_suffix(Type.list([Type.bitstring("abc")]));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("binaries that differ only in the last byte", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring("abc"), Type.bitstring("abd")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("binaries that differ only in the first byte", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring("xbc"), Type.bitstring("abc")]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("returns 0 when one of the binaries is empty", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring(""), Type.bitstring("a")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("the first binary is at both ends of the second one", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring("abc"), Type.bitstring("abcabc")]),
      );

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("the first binary is only at the end of the second one", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring("abc"), Type.bitstring("bcabc")]),
      );

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("keeps the shortest match when the last binary has it", () => {
      const result = longest_common_suffix(
        Type.list([
          Type.bitstring("dcba"),
          Type.bitstring("xcba"),
          Type.bitstring("yyba"),
        ]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("keeps the shortest match when a middle binary has it", () => {
      const result = longest_common_suffix(
        Type.list([
          Type.bitstring("dcba"),
          Type.bitstring("yyba"),
          Type.bitstring("xcba"),
        ]),
      );

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("counts bytes, not characters", () => {
      const result = longest_common_suffix(
        Type.list([Type.bitstring("é"), Type.bitstring("è")]),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("part that starts mid-byte", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const part = Bitstring.takeChunk(whole, 3, 16);

      const result = longest_common_suffix(
        Type.list([part, Bitstring.fromBytes([9, 8])]),
      );

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("raises ArgumentError when the list is empty", () => {
      assertBoxedError(
        () => longest_common_suffix(Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list is improper", () => {
      assertBoxedError(
        () =>
          longest_common_suffix(
            Type.improperList([Type.bitstring("a"), Type.bitstring("b")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains an atom", () => {
      assertBoxedError(
        () =>
          longest_common_suffix(
            Type.list([Type.bitstring("a"), Type.atom("b")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains an atom after an empty binary", () => {
      assertBoxedError(
        () =>
          longest_common_suffix(
            Type.list([Type.bitstring(""), Type.atom("a")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains a bitstring", () => {
      assertBoxedError(
        () =>
          longest_common_suffix(
            Type.list([Type.bitstring("a"), Type.bitstring([0, 0, 1])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the list contains a nested list", () => {
      assertBoxedError(
        () =>
          longest_common_suffix(
            Type.list([Type.bitstring("a"), Type.list([Type.bitstring("b")])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the argument is a binary", () => {
      assertBoxedError(
        () => longest_common_suffix(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("raises ArgumentError when the argument is an atom", () => {
      assertBoxedError(
        () => longest_common_suffix(Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a flat list of binaries"),
      );
    });

    it("error frame carries args and error_info", () => {
      const binaries = Type.list([Type.atom("a")]);

      let caught;

      try {
        longest_common_suffix(binaries);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("longest_common_suffix", Type.list([binaries])),
      ]);
    });
  });

  describe("match/2", () => {
    const match = Erlang_Binary["match/2"];

    it("delegates to match/3 with empty options", () => {
      const subject = Bitstring.fromText("hello world world");
      const pattern = Bitstring.fromText("world");
      const result = match(subject, pattern);

      // Verifies default options (no :global) - finds first match only
      assertBoxedStrictEqual(
        result,
        Type.tuple([Type.integer(6), Type.integer(5)]),
      );
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");

      let caught;

      try {
        match(subject, Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("match", Type.list([subject, Type.atom("bad")])),
      ]);
    });
  });

  describe("match/3", () => {
    const match = Erlang_Binary["match/3"];

    describe("finding patterns", () => {
      it("finds single pattern at start", () => {
        const subject = Bitstring.fromText("the rain in spain");
        const pattern = Bitstring.fromText("the");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(0), Type.integer(3)]),
        );
      });

      it("finds single pattern in middle", () => {
        const subject = Bitstring.fromText("the rain in spain");
        const pattern = Bitstring.fromText("ain");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(5), Type.integer(3)]),
        );
      });

      it("finds single pattern at end", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(6), Type.integer(5)]),
        );
      });

      it("returns nomatch when pattern not found", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("xyz");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });

      it("finds first occurrence when multiple matches exist", () => {
        const subject = Bitstring.fromText("abcabc");
        const pattern = Bitstring.fromText("abc");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(0), Type.integer(3)]),
        );
      });

      it("works with multi-byte patterns", () => {
        const subject = Bitstring.fromText("foo123bar");
        const pattern = Bitstring.fromText("123");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(3), Type.integer(3)]),
        );
      });

      it("finds first match with multiple patterns", () => {
        const subject = Bitstring.fromText("abcde");

        const pattern = Type.list([
          Bitstring.fromText("bcde"),
          Bitstring.fromText("cd"),
        ]);

        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(4)]),
        );
      });

      it("returns longest match when patterns start at same position", () => {
        const subject = Bitstring.fromText("abcde");

        const pattern = Type.list([
          Bitstring.fromText("ab"),
          Bitstring.fromText("abcd"),
        ]);

        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(0), Type.integer(4)]),
        );
      });

      it("returns longest match with three or more overlapping patterns", () => {
        const subject = Bitstring.fromText("abcdefgh");

        const pattern = Type.list([
          Bitstring.fromText("ab"),
          Bitstring.fromText("abc"),
          Bitstring.fromText("abcd"),
          Bitstring.fromText("abcde"),
        ]);

        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(0), Type.integer(5)]),
        );
      });

      it("works with compiled pattern", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const compiled = Erlang_Binary["compile_pattern/1"](pattern);
        const result = match(subject, compiled, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(6), Type.integer(5)]),
        );
      });

      it("works with bytes-based binary", () => {
        const subject = Bitstring.fromBytes([1, 2, 3, 4, 5]);
        const pattern = Bitstring.fromBytes([3, 4]);
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(2), Type.integer(2)]),
        );
      });

      it("returns nomatch when subject is empty", () => {
        const subject = Bitstring.fromText("");
        const pattern = Bitstring.fromText("a");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });

      it("returns nomatch when pattern is longer than subject", () => {
        const subject = Bitstring.fromText("ab");
        const pattern = Bitstring.fromText("abcdef");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });
    });

    describe("scope option - valid cases", () => {
      it("returns nomatch when pattern exists but not within scope", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");

        const options = Type.list([
          Type.tuple([Type.atom("scope"), Type.tuple([integer0, integer3])]),
        ]);

        const result = match(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });

      it("respects scope start position", () => {
        const subject = Bitstring.fromText("the rain in spain");
        const pattern = Bitstring.fromText("ain");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(5), Type.integer(8)]),
          ]),
        ]);

        const result = match(subject, pattern, options);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(5), Type.integer(3)]),
        );
      });

      it("finds match at start of scope", () => {
        const subject = Bitstring.fromText("abcdef");
        const pattern = Bitstring.fromText("cd");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(2), Type.integer(4)]),
          ]),
        ]);

        const result = match(subject, pattern, options);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(2), Type.integer(2)]),
        );
      });

      it("returns nomatch when pattern outside scope", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([integer0, Type.integer(5)]),
          ]),
        ]);

        const result = match(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });

      it("returns nomatch when scope length is zero", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("h");

        const options = Type.list([
          Type.tuple([Type.atom("scope"), Type.tuple([integer0, integer0])]),
        ]);

        const result = match(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.atom("nomatch"));
      });

      it("accepts negative scope length (reverse part)", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(11), Type.integer(-5)]),
          ]),
        ]);

        assert.deepStrictEqual(
          match(subject, pattern, options),
          Type.tuple([Type.integer(6), Type.integer(5)]),
        );
      });
    });

    describe("with empty options list", () => {
      it("works with empty options list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");
        const result = match(subject, pattern, Type.list());

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );
      });
    });

    describe("input validation", () => {
      it("raises ArgumentError if subject is not a binary", () => {
        const pattern = Bitstring.fromText("test");

        assertBoxedError(
          () => match(Type.atom("not_binary"), pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if subject is a non-binary bitstring", () => {
        const subject = Type.bitstring([1, 0, 1]);
        const pattern = Bitstring.fromText("test");

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
        );
      });

      it("raises ArgumentError when pattern is empty", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("");

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError with empty pattern list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list();

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError if pattern is not a binary or list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.atom("invalid");

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError if pattern list contains non-binary element", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list([Bitstring.fromText("ok"), Type.atom("bad")]);

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError with invalid compiled pattern reference", () => {
        const subject = Bitstring.fromText("test");
        const invalidRef = Erlang["make_ref/0"]();
        const pattern = Type.tuple([Type.atom("bm"), invalidRef]);

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is invalid and scope length is zero", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(0)]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });
    });

    describe("options validation", () => {
      it("raises ArgumentError if options is not a list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        assertBoxedError(
          () => match(subject, pattern, Type.atom("invalid")),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError if options is an improper list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.improperList([
          Type.atom("global"),
          Type.atom("tail"),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError with unknown atom option", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");
        const options = Type.list([Type.atom("unknown")]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError with malformed scope tuple", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.list([
          Type.tuple([Type.atom("scope"), Type.atom("bad")]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError when scope start exceeds subject length", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("t");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(10), integer1]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope extends beyond subject", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("st");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([integer0, Type.integer(100)]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError with negative scope start", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(-1), Type.integer(2)]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope start plus negative length is below zero", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(-1)]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError with non-integer scope start", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.atom("bad"), Type.integer(2)]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError with non-integer scope length", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.atom("bad")]),
          ]),
        ]);

        assertBoxedError(
          () => match(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");
      const options = Type.list();

      let caught;

      try {
        match(subject, Type.atom("bad"), options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "match",
          Type.list([subject, Type.atom("bad"), options]),
        ),
      ]);
    });

    it("error frame carries args and error_info for a scope not wholly inside the binary", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");

      const options = Type.list([
        Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(10)]),
        ]),
      ]);

      let caught;

      try {
        match(subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("match", Type.list([subject, pattern, options])),
      ]);
    });

    describe("client-only behaviour", () => {
      it("doesn't copy the subject's bytes", () => {
        // Bytes rather than text, so that encoding the text isn't counted
        const subject = Bitstring.fromBytes([97, 98, 99, 97, 98, 99]);
        const pattern = Bitstring.fromText("bc");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(2), Type.integer(4)]),
          ]),
        ]);

        const spy = sinon.spy(Uint8Array.prototype, "slice");
        let result;

        try {
          result = match(subject, pattern, options);
          sinon.assert.notCalled(spy);
        } finally {
          spy.restore();
        }

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(4), Type.integer(2)]),
        );
      });

      it("raises ArgumentError when the compiled pattern's type doesn't match its data", () => {
        const subject = Bitstring.fromText("abc");

        const compiledPattern = Erlang_Binary["compile_pattern/1"](
          Bitstring.fromText("b"),
        );

        const pattern = Type.tuple([
          Type.atom("ac"),
          Type.tupleGet(compiledPattern, 1),
        ]);

        assertBoxedError(
          () => match(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("doesn't register a single pattern that isn't compiled", () => {
        ERTS.binaryPatternRegistry.clear();

        const result = match(
          Bitstring.fromText("abcabc"),
          Bitstring.fromText("bc"),
          Type.list(),
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(ERTS.binaryPatternRegistry.size, 0);
      });

      it("doesn't register a list of patterns that isn't compiled", () => {
        ERTS.binaryPatternRegistry.clear();

        const result = match(
          Bitstring.fromText("abcabc"),
          Type.list([Bitstring.fromText("ca"), Bitstring.fromText("bc")]),
          Type.list(),
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(2)]),
        );

        assert.equal(ERTS.binaryPatternRegistry.size, 0);
      });
    });
  });

  describe("matches/2", () => {
    const matches = Erlang_Binary["matches/2"];

    it("delegates to matches/3 with empty options", () => {
      const subject = Bitstring.fromText("the rain in spain");
      const pattern = Bitstring.fromText("ai");

      const result = matches(subject, pattern);

      assert.deepStrictEqual(
        result,
        Type.list([
          Type.tuple([Type.integer(5), Type.integer(2)]),
          Type.tuple([Type.integer(14), Type.integer(2)]),
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");

      let caught;

      try {
        matches(subject, Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("matches", Type.list([subject, Type.atom("bad")])),
      ]);
    });
  });

  describe("matches/3", () => {
    const matches = Erlang_Binary["matches/3"];

    describe("finding patterns", () => {
      it("returns all non-overlapping matches", () => {
        const subject = Bitstring.fromText("banana bandana");
        const pattern = Bitstring.fromText("ana");

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.tuple([Type.integer(1), Type.integer(3)]),
            Type.tuple([Type.integer(11), Type.integer(3)]),
          ]),
        );
      });

      it("returns non-overlapping repeated matches", () => {
        const subject = Bitstring.fromText("aaaa");
        const pattern = Bitstring.fromText("aa");

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.tuple([Type.integer(0), Type.integer(2)]),
            Type.tuple([Type.integer(2), Type.integer(2)]),
          ]),
        );
      });

      it("prefers longer match when starting at same position", () => {
        const subject = Bitstring.fromText("abcde");

        const pattern = Type.list([
          Bitstring.fromText("bcde"),
          Bitstring.fromText("bc"),
          Bitstring.fromText("de"),
        ]);

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([Type.tuple([Type.integer(1), Type.integer(4)])]),
        );
      });

      it("works with compiled pattern", () => {
        const subject = Bitstring.fromText("the rain in spain");
        const pattern = Bitstring.fromText("ai");
        const compiled = Erlang_Binary["compile_pattern/1"](pattern);

        const result = matches(subject, compiled, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.tuple([Type.integer(5), Type.integer(2)]),
            Type.tuple([Type.integer(14), Type.integer(2)]),
          ]),
        );
      });

      it("works with bytes-based binary", () => {
        const subject = Bitstring.fromBytes([1, 2, 3, 2, 3, 4]);
        const pattern = Bitstring.fromBytes([2, 3]);

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.tuple([Type.integer(1), Type.integer(2)]),
            Type.tuple([Type.integer(3), Type.integer(2)]),
          ]),
        );
      });

      it("works with compiled Aho-Corasick pattern", () => {
        const subject = Bitstring.fromText("zabcbc");

        const pattern = Type.list([
          Bitstring.fromText("ab"),
          Bitstring.fromText("bc"),
        ]);

        const compiled = Erlang_Binary["compile_pattern/1"](pattern);
        const result = matches(subject, compiled, Type.list());

        assert.deepStrictEqual(
          result,
          Type.list([
            Type.tuple([Type.integer(1), Type.integer(2)]),
            Type.tuple([Type.integer(4), Type.integer(2)]),
          ]),
        );
      });

      it("returns empty list when no matches", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("xyz");

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(result, Type.list());
      });

      it("returns empty list when subject is empty", () => {
        const subject = Bitstring.fromText("");
        const pattern = Bitstring.fromText("a");

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(result, Type.list());
      });

      it("returns empty list when pattern is longer than subject", () => {
        const subject = Bitstring.fromText("ab");
        const pattern = Bitstring.fromText("abcdef");

        const result = matches(subject, pattern, Type.list());

        assert.deepStrictEqual(result, Type.list());
      });
    });

    describe("scope option", () => {
      it("finds matches only within scope", () => {
        const subject = Bitstring.fromText("the rain in spain");
        const pattern = Bitstring.fromText("ai");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(4), Type.integer(6)]),
          ]),
        ]);

        const result = matches(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Type.tuple([Type.integer(5), Type.integer(2)])]),
        );
      });

      it("returns empty list when scope length is zero", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(0)]),
          ]),
        ]);

        const result = matches(subject, pattern, options);

        assert.deepStrictEqual(result, Type.list());
      });

      it("supports negative scope length", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("wo");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(11), Type.integer(-5)]),
          ]),
        ]);

        const result = matches(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Type.tuple([Type.integer(6), Type.integer(2)])]),
        );
      });
    });

    describe("input validation", () => {
      it("raises ArgumentError if subject is not a binary", () => {
        const pattern = Bitstring.fromText("a");

        assertBoxedError(
          () => matches(Type.atom("not_binary"), pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if subject is a non-binary bitstring", () => {
        const subject = Type.bitstring([1, 0, 1]);
        const pattern = Bitstring.fromText("a");

        assertBoxedError(
          () => matches(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
        );
      });

      it("raises ArgumentError when pattern is invalid", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("");

        assertBoxedError(
          () => matches(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError with empty pattern list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list();

        assertBoxedError(
          () => matches(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError if pattern list contains non-binary element", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list([Bitstring.fromText("ok"), Type.atom("bad")]);

        assertBoxedError(
          () => matches(subject, pattern, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError with missing compiled pattern data", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");
        const compiled = Erlang_Binary["compile_pattern/1"](pattern);
        ERTS.binaryPatternRegistry.clear();

        assertBoxedError(
          () => matches(subject, compiled, Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });
    });

    describe("options validation", () => {
      it("raises ArgumentError if options is not a list", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        assertBoxedError(
          () => matches(subject, pattern, Type.atom("bad")),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError for improper list options", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.improperList([
          Type.atom("scope"),
          Type.atom("tail"),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError when unsupported option provided", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");
        const options = Type.list([Type.atom("global")]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError with malformed scope", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([Type.atom("scope"), Type.atom("bad")]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError when scope is out of range", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(10), Type.integer(1)]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope extends beyond subject", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(10)]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope start is negative", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(-1), Type.integer(2)]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope start plus negative length is below zero", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(-1)]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(
            3,
            "specified part is not wholly inside binary",
          ),
        );
      });

      it("raises ArgumentError when scope length is not an integer", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.atom("bad")]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError when scope elements are not integers", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("a");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.atom("bad"), Type.integer(1)]),
          ]),
        ]);

        assertBoxedError(
          () => matches(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");
      const options = Type.list();

      let caught;

      try {
        matches(subject, Type.atom("bad"), options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "matches",
          Type.list([subject, Type.atom("bad"), options]),
        ),
      ]);
    });
  });

  describe("part/2", () => {
    const part = Erlang_Binary["part/2"];

    const subject = Bitstring.fromText("abcde");

    const posLen = (pos, len) =>
      Type.tuple([Type.integer(pos), Type.integer(len)]);

    it("returns the part at a position with a positive length", () => {
      const result = part(subject, posLen(1, 2));
      assertBoxedStrictEqual(result, Bitstring.fromText("bc"));
    });

    it("returns the part before a position with a negative length", () => {
      const result = part(subject, posLen(5, -2));
      assertBoxedStrictEqual(result, Bitstring.fromText("de"));
    });

    it("returns an empty binary for a zero length at the end", () => {
      const result = part(subject, posLen(5, 0));
      assertBoxedStrictEqual(result, textBasedEmptyBinary);
    });

    it("raises ArgumentError when the part runs past the end", () => {
      assertBoxedError(
        () => part(subject, posLen(4, 2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position is negative", () => {
      assertBoxedError(
        () => part(subject, posLen(-1, 2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when a negative length runs past the start", () => {
      assertBoxedError(
        () => part(subject, posLen(0, -1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the length is a big integer", () => {
      const posLenArg = Type.tuple([Type.integer(2), Type.integer(2n ** 60n)]);

      assertBoxedError(
        () => part(subject, posLenArg),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position and length is not a tuple", () => {
      assertBoxedError(
        () => part(subject, Type.atom("x")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a valid {Pos,Length} tuple"),
      );
    });

    it("raises ArgumentError when the position and length is a 3-tuple", () => {
      const posLenArg = Type.tuple([integer1, Type.integer(2), integer3]);

      assertBoxedError(
        () => part(subject, posLenArg),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a valid {Pos,Length} tuple"),
      );
    });

    it("raises ArgumentError when the length is not an integer", () => {
      const posLenArg = Type.tuple([integer1, Type.atom("a")]);

      assertBoxedError(
        () => part(subject, posLenArg),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a valid {Pos,Length} tuple"),
      );
    });

    it("raises ArgumentError when the position is past the end", () => {
      assertBoxedError(
        () => part(subject, posLen(6, 0)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError when the position is past the end with a negative length", () => {
      assertBoxedError(
        () => part(subject, posLen(6, -1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError when the subject is a bitstring", () => {
      const bitstring = Type.bitstring([0, 0, 1]);

      assertBoxedError(
        () => part(bitstring, posLen(0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError when the subject is not a binary", () => {
      assertBoxedError(
        () => part(Type.atom("a"), posLen(0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError when neither argument is valid", () => {
      assertBoxedError(
        () => part(Type.atom("a"), Type.atom("x")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a binary"],
          [2, "not a valid {Pos,Length} tuple"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const posLenArg = posLen(4, 2);

      let caught;

      try {
        part(subject, posLenArg);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("part", Type.list([subject, posLenArg])),
      ]);
    });

    describe("client-only behaviour", () => {
      it("replaces a lone surrogate in the subject's text with U+FFFD for the whole range", () => {
        // The lone surrogate takes 3 bytes.
        const result = part(Bitstring.fromText("a\ud800"), posLen(0, 4));

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  describe("part/3", () => {
    const part = Erlang_Binary["part/3"];

    const subject = Bitstring.fromText("abcde");

    it("returns the part at a position with a positive length", () => {
      const result = part(subject, Type.integer(1), Type.integer(2));

      assertBoxedStrictEqual(result, Bitstring.fromText("bc"));
    });

    it("returns the part before a position with a negative length", () => {
      const result = part(subject, Type.integer(5), Type.integer(-1));

      assertBoxedStrictEqual(result, Bitstring.fromText("e"));
    });

    it("returns an empty binary for a zero length at the end", () => {
      const result = part(subject, Type.integer(5), Type.integer(0));

      assertBoxedStrictEqual(result, textBasedEmptyBinary);
    });

    it("returns the whole binary for the whole range", () => {
      const result = part(subject, Type.integer(0), Type.integer(5));

      assertBoxedStrictEqual(result, Bitstring.fromText("abcde"));
    });

    it("returns a part of a subject that starts mid-byte", () => {
      const whole = Bitstring.fromBytes([255, 1, 2, 3]);
      const midByteSubject = Bitstring.takeChunk(whole, 3, 16);
      const result = part(midByteSubject, integer1, integer1);

      assertBoxedStrictEqual(result, Bitstring.fromBytes([8]));
    });

    it("raises ArgumentError when the part runs past the end", () => {
      assertBoxedError(
        () => part(subject, Type.integer(4), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError when a negative length runs past the start", () => {
      assertBoxedError(
        () => part(subject, Type.integer(0), Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError when the length is a big integer", () => {
      assertBoxedError(
        () => part(subject, Type.integer(2), Type.integer(2n ** 60n)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError when the position is past the end", () => {
      assertBoxedError(
        () => part(subject, Type.integer(6), Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position is past the end with a negative length", () => {
      assertBoxedError(
        () => part(subject, Type.integer(6), Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position is negative", () => {
      assertBoxedError(
        () => part(subject, Type.integer(-1), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position is a big integer", () => {
      assertBoxedError(
        () => part(subject, Type.integer(2n ** 60n), Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError when the position is not an integer", () => {
      assertBoxedError(
        () => part(subject, Type.atom("a"), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError when the length is not an integer", () => {
      assertBoxedError(
        () => part(subject, Type.integer(1), Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError when the position is past the end and the length is not an integer", () => {
      assertBoxedError(
        () => part(subject, Type.integer(6), Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError when the position is negative and the length is not an integer", () => {
      assertBoxedError(
        () => part(subject, Type.integer(-1), Type.atom("a")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "out of range"],
          [3, "not an integer"],
        ]),
      );
    });

    it("raises ArgumentError when the subject is a bitstring", () => {
      assertBoxedError(
        () => part(Type.bitstring([0, 0, 1]), Type.integer(0), Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
      );
    });

    it("raises ArgumentError when the subject is not a binary", () => {
      assertBoxedError(
        () => part(Type.atom("a"), Type.integer(0), Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError when no argument is valid", () => {
      assertBoxedError(
        () => part(Type.atom("a"), Type.atom("x"), Type.atom("x")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a binary"],
          [2, "not an integer"],
          [3, "not an integer"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [subject, Type.integer(4), Type.integer(2)];

      let caught;

      try {
        part(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("part", Type.list(args)),
      ]);
    });

    describe("client-only behaviour", () => {
      it("replaces a lone surrogate in the subject's text with U+FFFD for the whole range", () => {
        // The lone surrogate takes 3 bytes.
        const result = part(
          Bitstring.fromText("a\ud800"),
          integer0,
          Type.integer(4),
        );

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  describe("referenced_byte_size/1", () => {
    const testedFun = Erlang_Binary["referenced_byte_size/1"];

    const buildWhole = () =>
      Erlang_Binary["copy/2"](Bitstring.fromText("a"), Type.integer(100));

    const zeroBits = (bitCount) => Type.bitstring(new Array(bitCount).fill(0));

    it("empty binary", () => {
      assert.deepStrictEqual(testedFun(textBasedEmptyBinary), integer0);
    });

    it("small binary", () => {
      assert.deepStrictEqual(testedFun(Bitstring.fromText("abc")), integer3);
    });

    it("whole large binary", () => {
      assert.deepStrictEqual(testedFun(buildWhole()), Type.integer(100));
    });

    it("part of a larger binary", () => {
      const part = Bitstring.takeChunk(buildWhole(), 0, 8 * 70);

      assert.deepStrictEqual(testedFun(part), Type.integer(100));
    });

    it("part that starts 3 bits in", () => {
      const part = Bitstring.takeChunk(buildWhole(), 3, 8 * 70);

      assert.deepStrictEqual(testedFun(part), Type.integer(100));
    });

    it("part that starts 1 bit in and spans all the bytes", () => {
      const part = Bitstring.takeChunk(buildWhole(), 1, 8 * 99);

      assert.deepStrictEqual(testedFun(part), Type.integer(100));
    });

    it("copy of a part of a larger binary", () => {
      const part = Bitstring.takeChunk(buildWhole(), 0, 8 * 70);
      const copy = Erlang_Binary["copy/1"](part);

      assert.deepStrictEqual(testedFun(copy), Type.integer(70));
    });

    it("bitstring with less than a byte", () => {
      assert.deepStrictEqual(testedFun(Type.bitstring([0, 0, 1])), integer0);
    });

    it("bitstring of up to 512 bits with leftover bits", () => {
      const subject = Type.bitstring([...new Array(18).fill(0), 1]);

      assert.deepStrictEqual(testedFun(subject), Type.integer(2));
    });

    it("bitstring of 513 bits", () => {
      assert.deepStrictEqual(testedFun(zeroBits(513)), Type.integer(65));
    });

    it("bitstring of 801 bits", () => {
      assert.deepStrictEqual(testedFun(zeroBits(801)), Type.integer(101));
    });

    it("raises ArgumentError if the argument is not a bitstring", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("referenced_byte_size", Type.list([atomAbc])),
      ]);
    });

    // The BEAM gives other numbers here, see the comment above the port.
    describe("client-only behaviour", () => {
      it("part of up to 64 bytes gives the larger binary's size", () => {
        const part = Bitstring.takeChunk(buildWhole(), 0, 8 * 10);

        assert.deepStrictEqual(testedFun(part), Type.integer(100));
      });

      it("binary built by appending gives its buffer's size with the spare room", () => {
        const append = (acc, value) =>
          Bitstring.build([
            ["append", 1, 1, false, acc, null],
            ["integer", 2, 1, false, Type.integer(value), Type.integer(8)],
          ]);

        // The second append makes a buffer twice the 3 bytes it needs.
        const subject = append(append(Bitstring.fromText("a"), 98), 99);

        assert.deepStrictEqual(testedFun(subject), Type.integer(6));
        assert.equal(Bitstring.toText(subject), "abc");
      });

      it("part that starts mid-byte gives its own size once its bytes are read", () => {
        const part = Bitstring.takeChunk(buildWhole(), 3, 8 * 70);
        assert.deepStrictEqual(testedFun(part), Type.integer(100));

        Bitstring.toBytes(part);
        assert.deepStrictEqual(testedFun(part), Type.integer(70));
      });

      it("part that ends mid-byte gives its own size once its bytes are read, if bits after its last one are set", () => {
        const whole = Bitstring.fromBytes(new Uint8Array(100).fill(255));
        const part = Bitstring.takeChunk(whole, 0, 564);
        assert.deepStrictEqual(testedFun(part), Type.integer(100));

        Bitstring.toBytes(part);
        assert.deepStrictEqual(testedFun(part), Type.integer(71));
      });
    });
  });

  describe("replace/4", () => {
    const replace = Erlang_Binary["replace/4"];

    describe("basic replacement", () => {
      it("replaces first occurrence of pattern", () => {
        const subject = Bitstring.fromText("hello world world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("universe");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(
          result,
          Bitstring.fromText("hello universe world"),
        );
      });

      it("returns original subject when pattern not found", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("xyz");
        const replacement = Bitstring.fromText("abc");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, subject);
      });

      it("replaces single pattern with multiple patterns in list", () => {
        const subject = Bitstring.fromText("hello world");

        const pattern = Type.list([
          Bitstring.fromText("world"),
          Bitstring.fromText("hello"),
        ]);

        const replacement = Bitstring.fromText("X");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("X world"));
      });

      it("works with empty replacement", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello "));
      });

      it("works with bytes-based binaries", () => {
        const subject = Bitstring.fromBytes([1, 2, 3, 4, 5]);
        const pattern = Bitstring.fromBytes([3, 4]);
        const replacement = Bitstring.fromBytes([9, 9]);
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assert.deepStrictEqual(
          Array.from(Bitstring.toBytes(result)),
          [1, 2, 9, 9, 5],
        );
      });

      it("keeps a leading byte order mark", () => {
        const subject = Bitstring.fromBytes([
          0xef, 0xbb, 0xbf, 0x61, 0x2c, 0x62,
        ]);
        const pattern = Bitstring.fromText(",");
        const replacement = Bitstring.fromText(";");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("\uFEFFa;b"));
      });
    });

    describe("with :global option", () => {
      it("replaces all occurrences with :global", () => {
        const subject = Bitstring.fromText("hello world world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("universe");
        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(
          result,
          Bitstring.fromText("hello universe universe"),
        );
      });

      it("replaces with multiple patterns globally", () => {
        const subject = Bitstring.fromText("hello-world_test");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("_"),
        ]);

        const replacement = Bitstring.fromText("X");
        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("helloXworldXtest"));
      });

      it("handles consecutive patterns with :global", () => {
        const subject = Bitstring.fromText("a--b--c");
        const pattern = Bitstring.fromText("-");
        const replacement = Bitstring.fromText("X");
        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("aXXbXXc"));
      });

      it("handles empty replacement with :global", () => {
        const subject = Bitstring.fromText("a1b1c1");
        const pattern = Bitstring.fromText("1");
        const replacement = Bitstring.fromText("");
        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("abc"));
      });
    });

    describe("with :insert_replaced option", () => {
      it("inserts matched part at single position", () => {
        const subject = Bitstring.fromText("abcde");
        const pattern = Bitstring.fromText("bcd");
        const replacement = Bitstring.fromText("[");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(1)]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        // "bcd" is matched and inserted at position 1 in "["
        // Result should be "[bcd"
        assertBoxedStrictEqual(result, Bitstring.fromText("a[bcd" + "e"));
      });

      it("keeps a byte order mark that starts the inserted part", () => {
        const subject = Bitstring.fromBytes([0x61, 0xef, 0xbb, 0xbf, 0x62]);
        const pattern = Bitstring.fromBytes([0xef, 0xbb, 0xbf]);
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(0)]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("a\uFEFF[]b"));
      });

      it("inserts matched part at beginning", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(0)]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello world[]"));
      });

      it("inserts matched part at end", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(2)]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello []world"));
      });

      it("inserts matched part at multiple positions", () => {
        const subject = Bitstring.fromText("abcde");
        const pattern = Bitstring.fromText("cd");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([
            Type.atom("insert_replaced"),
            Type.list([Type.integer(1), Type.integer(1)]),
          ]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("ab[cdcd]e"));
      });

      it("uses the last of repeated options", () => {
        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.atom("invalid")]),
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(-1), Type.atom("invalid")]),
          ]),
          Type.tuple([Type.atom("insert_replaced"), Type.integer(1)]),
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(3)]),
          ]),
        ]);

        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          Bitstring.fromText("[]"),
          options,
        );

        assertBoxedStrictEqual(result, Bitstring.fromText("a[b]c"));
      });

      it("is ignored with a function replacement, whatever its value is", () => {
        const fun = syncFunFixture(["_matched"], (_context) =>
          Bitstring.fromText("X"),
        );

        const values = [
          Type.integer(5),
          Type.integer(-1),
          Type.atom("invalid"),
          Type.list([Type.integer(1), Type.atom("invalid")]),
          Type.improperList([Type.integer(1), Type.integer(2)]),
        ];

        for (const value of values) {
          const options = Type.list([
            Type.tuple([Type.atom("insert_replaced"), value]),
          ]);

          const result = replace(
            Bitstring.fromText("abc"),
            Bitstring.fromText("b"),
            fun,
            options,
          );

          assertBoxedStrictEqual(result, Bitstring.fromText("aXc"));
        }
      });

      it("works with :global and :insert_replaced", () => {
        const subject = Bitstring.fromText("a-a-a");
        const pattern = Bitstring.fromText("a");
        const replacement = Bitstring.fromText("x");

        const options = Type.list([
          Type.atom("global"),
          Type.tuple([Type.atom("insert_replaced"), Type.integer(1)]),
        ]);

        const result = replace(subject, pattern, replacement, options);
        const expectedBinary = Bitstring.fromText("xa-xa-xa");
        const expectedPositions = [0n, 2n, 4n];

        const matches = Erlang_Binary["matches/2"](subject, pattern);
        const positions = Array.from(Type.listItems(matches), (match) =>
          Type.integerToBigInt(Type.tupleGet(match, 0)),
        );

        assertBoxedStrictEqual(result, expectedBinary);
        assert.deepStrictEqual(positions, expectedPositions);
      });
    });

    describe("with replacement function", () => {
      it("uses function for replacement", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("matched")],
              guards: [],
              body: (context) => {
                const matched = context.vars.matched;
                return Bitstring.fromText(
                  "[" + Bitstring.toText(matched) + "]",
                );
              },
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello [world]"));
      });

      it("calls function for each match with :global", () => {
        const subject = Bitstring.fromText("abcabc");
        const pattern = Bitstring.fromText("ab");
        let callCount = 0;

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("_matched")],
              guards: [],
              body: (_context) => {
                callCount++;
                return Bitstring.fromText("X");
              },
            },
          ],
          contextFixture(),
        );

        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, pattern, replacement, options);

        assert.equal(callCount, 2);
        assertBoxedStrictEqual(result, Bitstring.fromText("XcXc"));
      });

      it("passes a matched part that isn't valid UTF-8", () => {
        const subject = Bitstring.fromBytes([97, 255, 254, 98]);
        const pattern = Bitstring.fromBytes([255, 254]);

        const replacement = syncFunFixture(["matched"], (context) =>
          Bitstring.concat([context.vars.matched, Bitstring.fromText("X")]),
        );

        const result = replace(subject, pattern, replacement, Type.list());

        assertBoxedStrictEqual(
          result,
          Bitstring.fromBytes([97, 255, 254, 88, 98]),
        );
      });

      it("accepts a list with the matched part and a byte from the function", () => {
        const fun = syncFunFixture(["matched"], (context) => {
          const matched = context.vars.matched;
          return Type.list([matched, Type.integer(122)]);
        });
        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );

        assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 98, 122, 99]));
      });

      it("accepts nested lists from the function", () => {
        const fun = syncFunFixture(["matched"], (context) => {
          const matched = context.vars.matched;
          return Type.list([
            Type.list([Type.integer(122), Type.list([matched])]),
            Type.integer(122),
          ]);
        });
        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );

        assertBoxedStrictEqual(
          result,
          Bitstring.fromBytes([97, 122, 98, 122, 99]),
        );
      });

      it("accepts an improper list that ends with a binary from the function", () => {
        const fun = syncFunFixture(["matched"], (context) => {
          const matched = context.vars.matched;
          return Type.improperList([Type.integer(122), matched]);
        });
        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );

        assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 122, 98, 99]));
      });

      it("accepts an empty list from the function", () => {
        const fun = syncFunFixture(["_matched"], (_context) => Type.list());
        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );

        assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 99]));
      });

      it("accepts a bare byte from the function", () => {
        const fun = syncFunFixture(["_matched"], (_context) => Type.integer(5));
        const result = replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );

        assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 5, 99]));
      });

      it("raises ArgumentError if the function returns a bitstring", () => {
        const fun = syncFunFixture(["_matched"], (_context) =>
          Type.bitstring([1, 0, 1]),
        );

        assertBoxedError(
          () =>
            replace(
              Bitstring.fromText("abc"),
              Bitstring.fromText("b"),
              fun,
              Type.list(),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if the function returns an integer that isn't a byte", () => {
        const fun = syncFunFixture(["_matched"], (_context) =>
          Type.integer(300),
        );

        assertBoxedError(
          () =>
            replace(
              Bitstring.fromText("abc"),
              Bitstring.fromText("b"),
              fun,
              Type.list(),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if the function returns an improper list that ends with an atom", () => {
        const fun = syncFunFixture(["matched"], (context) => {
          const matched = context.vars.matched;
          return Type.improperList([matched, Type.atom("foo")]);
        });

        assertBoxedError(
          () =>
            replace(
              Bitstring.fromText("abc"),
              Bitstring.fromText("b"),
              fun,
              Type.list(),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if the function returns a list with an integer that isn't a byte", () => {
        const fun = syncFunFixture(["matched"], (context) => {
          const matched = context.vars.matched;
          return Type.list([matched, Type.integer(300)]);
        });

        assertBoxedError(
          () =>
            replace(
              Bitstring.fromText("abc"),
              Bitstring.fromText("b"),
              fun,
              Type.list(),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("returns a new binary when the matched part is the whole subject", () => {
        const large = Bitstring.fromBytes(new Uint8Array(1000));
        const part = Erlang_Binary["part/3"](
          large,
          Type.integer(0),
          Type.integer(100),
        );
        const fun = syncFunFixture(["_matched"], (_context) => part);
        const matched = Bitstring.fromText("b");

        const result = replace(matched, matched, fun, Type.list());

        assertBoxedStrictEqual(
          Erlang_Binary["referenced_byte_size/1"](result),
          Type.integer(100),
        );
      });

      it("calls the function for every match before a bad result raises", () => {
        let callCount = 0;

        const fun = syncFunFixture(["_matched"], (_context) => {
          callCount++;
          return Type.atom("foo");
        });

        assertBoxedError(
          () =>
            replace(
              Bitstring.fromText("abcb"),
              Bitstring.fromText("b"),
              fun,
              Type.list([Type.atom("global")]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );

        assert.equal(callCount, 2);
      });

      it("raises ArgumentError if the function returns an atom", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("_matched")],
              guards: [],
              body: (_context) => Type.atom("not_binary"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if function arity is not 1", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          2,
          [
            {
              params: (_context) => [
                Type.variablePattern("_matched"),
                Type.variablePattern("_extra"),
              ],
              guards: [],
              body: (_context) => Bitstring.fromText("X"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError if function arity is not 1 and the pattern has no match", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("z");

        const replacement = clauseFunFixture(
          2,
          [
            {
              params: (_context) => [
                Type.variablePattern("_matched"),
                Type.variablePattern("_extra"),
              ],
              guards: [],
              body: (_context) => Bitstring.fromText("X"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError if function arity is zero", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          0,
          [
            {
              params: (_context) => [],
              guards: [],
              body: (_context) => Bitstring.fromText("X"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError if the function raises", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("_matched")],
              guards: [],
              body: (_context) =>
                Interpreter.raiseError("RuntimeError", "boom"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if the function throws", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("_matched")],
              guards: [],
              body: (_context) => Erlang["throw/1"](Type.atom("boom")),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if the function exits", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Type.variablePattern("_matched")],
              guards: [],
              body: (_context) => Erlang["exit/1"](Type.atom("boom")),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError if no function clause matches", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");

        const replacement = clauseFunFixture(
          1,
          [
            {
              params: (_context) => [Bitstring.fromText("x")],
              guards: [],
              body: (_context) => Bitstring.fromText("X"),
            },
          ],
          contextFixture(),
        );

        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });
    });

    describe("with :scope option", () => {
      it("respects scope when replacing", () => {
        const subject = Bitstring.fromText("abc def abc");
        const pattern = Bitstring.fromText("abc");
        const replacement = Bitstring.fromText("X");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(8), Type.integer(3)]),
          ]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("abc def X"));
      });

      it("replaces pattern within scope", () => {
        const subject = Bitstring.fromText("abc def abc");
        const pattern = Bitstring.fromText("abc");
        const replacement = Bitstring.fromText("X");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(3)]),
          ]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("X def abc"));
      });

      it("handles scope with global", () => {
        const subject = Bitstring.fromText("abc def abc ghi abc");
        const pattern = Bitstring.fromText("abc");
        const replacement = Bitstring.fromText("X");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(15)]),
          ]),
          Type.atom("global"),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("X def X ghi abc"));
      });

      it("keeps the text around the scope with a replacement function", () => {
        const subject = Bitstring.fromText("abc abc abc abc");
        const pattern = Bitstring.fromText("abc");

        const replacement = syncFunFixture(["matched"], (context) =>
          Bitstring.fromText(`[${Bitstring.toText(context.vars.matched)}]`),
        );

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(4), Type.integer(8)]),
        ]);

        assertBoxedStrictEqual(
          replace(subject, pattern, replacement, Type.list([scope])),
          Bitstring.fromText("abc [abc] abc abc"),
        );

        assertBoxedStrictEqual(
          replace(
            subject,
            pattern,
            replacement,
            Type.list([scope, Type.atom("global")]),
          ),
          Bitstring.fromText("abc [abc] [abc] abc"),
        );
      });

      it("keeps the text around the scope with :insert_replaced", () => {
        const subject = Bitstring.fromText("abc abc abc abc");
        const pattern = Bitstring.fromText("abc");
        const replacement = Bitstring.fromText("[]");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(4), Type.integer(8)]),
        ]);

        const insertReplaced = Type.tuple([
          Type.atom("insert_replaced"),
          Type.integer(1),
        ]);

        assertBoxedStrictEqual(
          replace(
            subject,
            pattern,
            replacement,
            Type.list([scope, insertReplaced]),
          ),
          Bitstring.fromText("abc [abc] abc abc"),
        );

        assertBoxedStrictEqual(
          replace(
            subject,
            pattern,
            replacement,
            Type.list([scope, insertReplaced, Type.atom("global")]),
          ),
          Bitstring.fromText("abc [abc] [abc] abc"),
        );
      });

      it("returns original subject when scope length is zero", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const replacement = Bitstring.fromText("universe");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(0)]),
          ]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, subject);
      });

      it("supports negative scope length within range", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("t");
        const replacement = Bitstring.fromText("x");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(1), Type.integer(-1)]),
          ]),
        ]);

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("xest"));
      });
    });

    describe("with compiled pattern", () => {
      it("works with compiled Boyer-Moore pattern", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const compiled = Erlang_Binary["compile_pattern/1"](pattern);
        const replacement = Bitstring.fromText("universe");
        const options = Type.list();

        const result = replace(subject, compiled, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello universe"));
      });

      it("works with compiled Aho-Corasick pattern", () => {
        const subject = Bitstring.fromText("hello-world");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("o"),
        ]);

        const compiled = Erlang_Binary["compile_pattern/1"](pattern);
        const replacement = Bitstring.fromText("X");
        const options = Type.list([Type.atom("global")]);

        const result = replace(subject, compiled, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hellXXwXrld"));
      });
    });

    describe("edge cases", () => {
      it("works with empty subject", () => {
        const subject = Bitstring.fromText("");
        const pattern = Bitstring.fromText("x");
        const replacement = Bitstring.fromText("y");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText(""));
      });

      it("works when pattern equals entire subject", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("hello");
        const replacement = Bitstring.fromText("world");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("world"));
      });

      it("works when replacement is longer than pattern", () => {
        const subject = Bitstring.fromText("hi");
        const pattern = Bitstring.fromText("i");
        const replacement = Bitstring.fromText("ello world");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hello world"));
      });

      it("works when replacement is shorter than pattern", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("hello");
        const replacement = Bitstring.fromText("hi");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("hi world"));
      });

      it("works with single character subject", () => {
        const subject = Bitstring.fromText("a");
        const pattern = Bitstring.fromText("a");
        const replacement = Bitstring.fromText("b");
        const options = Type.list();

        const result = replace(subject, pattern, replacement, options);

        assertBoxedStrictEqual(result, Bitstring.fromText("b"));
      });
    });

    describe("client-only behaviour", () => {
      const subject = Bitstring.fromText("hello world");
      const noMatchPattern = Bitstring.fromText("xyz");
      const replacement = Bitstring.fromText("[]");

      const insertReplacedOptions = Type.list([
        Type.atom("global"),
        Type.tuple([Type.atom("insert_replaced"), Type.integer(1)]),
      ]);

      it("returns the subject itself when a binary replacement has no match", () => {
        const result = replace(
          subject,
          noMatchPattern,
          replacement,
          Type.list(),
        );

        assert.strictEqual(result, subject);
      });

      it("returns the subject itself when a function replacement has no match", () => {
        const fun = syncFunFixture(["_matched"], (_context) => replacement);
        const result = replace(subject, noMatchPattern, fun, Type.list());

        assert.strictEqual(result, subject);
      });

      it("returns the subject itself when :insert_replaced has no match", () => {
        const result = replace(
          subject,
          noMatchPattern,
          replacement,
          insertReplacedOptions,
        );

        assert.strictEqual(result, subject);
      });

      it("doesn't make the replacement's bytes when nothing matches", () => {
        const textReplacement = Bitstring.fromText("[]");
        replace(subject, noMatchPattern, textReplacement, Type.list());

        // Still the same as a fresh term, so it holds no bytes
        assert.deepStrictEqual(textReplacement, Bitstring.fromText("[]"));
      });

      it("doesn't make the replacement's bytes when the parts hold text", () => {
        const textReplacement = Bitstring.fromText("[]");

        const result = replace(
          subject,
          Bitstring.fromText("o"),
          textReplacement,
          Type.list([Type.atom("global")]),
        );

        // Still the same as a fresh term, so it holds no bytes
        assert.deepStrictEqual(textReplacement, Bitstring.fromText("[]"));
        assertBoxedStrictEqual(result, Bitstring.fromText("hell[] w[]rld"));
      });

      it("decodes nothing when the function ignores the matched part", () => {
        const fun = syncFunFixture(["_matched"], (_context) => replacement);
        const options = Type.list([Type.atom("global")]);
        let result;

        const decodeCallCount = countDecodeCalls(() => {
          result = replace(subject, Bitstring.fromText("o"), fun, options);
        });

        assert.equal(decodeCallCount, 0);
        assertBoxedStrictEqual(result, Bitstring.fromText("hell[] w[]rld"));
      });

      it("decodes nothing with :insert_replaced", () => {
        let result;

        const decodeCallCount = countDecodeCalls(() => {
          result = replace(
            subject,
            Bitstring.fromText("o"),
            replacement,
            insertReplacedOptions,
          );
        });

        assert.equal(decodeCallCount, 0);
        assertBoxedStrictEqual(result, Bitstring.fromText("hell[o] w[o]rld"));
      });
    });

    describe("error cases", () => {
      it("raises ArgumentError if subject is not a binary", () => {
        const subject = Type.atom("test");
        const pattern = Bitstring.fromText("test");
        const replacement = Bitstring.fromText("x");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if subject is non-binary bitstring", () => {
        const subject = Type.bitstring([1, 0, 1]);
        const pattern = Bitstring.fromText("test");
        const replacement = Bitstring.fromText("x");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
        );
      });

      it("raises ArgumentError when pattern is empty", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("");
        const replacement = Bitstring.fromText("x");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when insert_replaced position exceeds replacement length", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("X");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(10)]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError for invalid options", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("es");
        const replacement = Bitstring.fromText("x");
        const options = Type.atom("invalid");

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError for improper list options", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("t");
        const replacement = Bitstring.fromText("x");

        const options = Type.improperList([
          Type.atom("global"),
          Type.atom("bad"),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when scope start exceeds subject length", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("t");
        const replacement = Bitstring.fromText("x");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(10), Type.integer(1)]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when scope extends beyond subject", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("st");
        const replacement = Bitstring.fromText("x");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(100)]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when scope start plus negative length is below zero", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("t");
        const replacement = Bitstring.fromText("x");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(0), Type.integer(-1)]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when replacement is an atom", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Type.atom("invalid");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError when replacement is an integer", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Type.integer(123);
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError when replacement is a list", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Type.list([Type.integer(1)]);
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not a valid replacement"),
        );
      });

      it("raises ArgumentError when pattern is a list with non-binary element", () => {
        const subject = Bitstring.fromText("hello");

        const pattern = Type.list([
          Bitstring.fromText("l"),
          Type.atom("invalid"),
        ]);

        const replacement = Bitstring.fromText("X");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is an empty list", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Type.list([]);
        const replacement = Bitstring.fromText("X");
        const options = Type.list();

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when insert_replaced has negative position", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.integer(-1)]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when insert_replaced value is an atom", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), Type.atom("invalid")]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when insert_replaced list contains non-integer", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([
            Type.atom("insert_replaced"),
            Type.list([Type.integer(1), Type.atom("invalid")]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when insert_replaced is an improper list", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("[]");

        const improperPositions = Type.improperList([
          Type.integer(1),
          Type.integer(2),
        ]);

        const options = Type.list([
          Type.tuple([Type.atom("insert_replaced"), improperPositions]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      it("raises ArgumentError when insert_replaced list contains negative integer", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("[]");

        const options = Type.list([
          Type.tuple([
            Type.atom("insert_replaced"),
            Type.list([Type.integer(1), Type.integer(-1)]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });

      describe("when nothing matches", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("x");
        const replacement = Bitstring.fromText("[]");

        const insertReplaced = (value) =>
          Type.tuple([Type.atom("insert_replaced"), value]);

        const scope = (start, length) =>
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(start), Type.integer(length)]),
          ]);

        const assertInvalidOptions = (options) => {
          assertBoxedError(
            () => replace(subject, pattern, replacement, options),
            "ArgumentError",
            buildArgumentErrorMsg(4, "invalid options"),
          );
        };

        it("raises ArgumentError when insert_replaced position exceeds replacement length", () => {
          assertInvalidOptions(Type.list([insertReplaced(Type.integer(5))]));
        });

        it("raises ArgumentError when the only position in the insert_replaced list exceeds replacement length", () => {
          assertInvalidOptions(
            Type.list([insertReplaced(Type.list([Type.integer(5)]))]),
          );
        });

        it("raises ArgumentError when one position in the insert_replaced list exceeds replacement length", () => {
          assertInvalidOptions(
            Type.list([
              insertReplaced(Type.list([Type.integer(1), Type.integer(5)])),
            ]),
          );
        });

        it("raises ArgumentError when the last of repeated insert_replaced options exceeds replacement length", () => {
          assertInvalidOptions(
            Type.list([
              insertReplaced(Type.integer(1)),
              insertReplaced(Type.integer(5)),
            ]),
          );
        });

        it("raises ArgumentError when insert_replaced position exceeds replacement length, with a scope", () => {
          assertInvalidOptions(
            Type.list([scope(0, 2), insertReplaced(Type.integer(5))]),
          );
        });

        it("raises ArgumentError when insert_replaced position exceeds replacement length, with an empty scope", () => {
          assertInvalidOptions(
            Type.list([scope(0, 0), insertReplaced(Type.integer(5))]),
          );
        });

        it("raises ArgumentError when insert_replaced position is a huge integer", () => {
          assertInvalidOptions(
            Type.list([insertReplaced(Type.integer(10n ** 30n))]),
          );
        });
      });

      it("raises ArgumentError when scope start is negative", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("l");
        const replacement = Bitstring.fromText("X");

        const options = Type.list([
          Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(-1), Type.integer(5)]),
          ]),
        ]);

        assertBoxedError(
          () => replace(subject, pattern, replacement, options),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid options"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const options = Type.list();

      let caught;

      try {
        replace(subject, pattern, Type.atom("bad"), options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, Type.atom("bad"), options]),
        ),
      ]);
    });

    it("error frame carries the badopt cause for an unknown option", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const replacement = Type.bitstring("x");
      const options = Type.list([Type.atom("bad")]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
          "badopt",
        ),
      ]);
    });

    it("error frame carries the badopt cause for an unknown option with a subject that is not a binary", () => {
      const subject = Type.atom("abc");
      const pattern = Type.bitstring("b");
      const replacement = Type.bitstring("[]");
      const options = Type.list([Type.atom("bad")]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
          "badopt",
        ),
      ]);
    });

    it("error frame carries the badopt cause for an unknown option with a subject that is a non-binary bitstring", () => {
      const subject = Type.bitstring([1, 0, 1]);
      const pattern = Type.bitstring("b");
      const replacement = Type.bitstring("[]");
      const options = Type.list([Type.atom("bad")]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
          "badopt",
        ),
      ]);
    });

    it("error frame carries the badopt cause for an unknown option after an invalid insert_replaced value", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const replacement = Type.bitstring("[]");
      const options = Type.list([
        Type.tuple([Type.atom("insert_replaced"), Type.atom("invalid")]),
        Type.atom("bad"),
      ]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
          "badopt",
        ),
      ]);
    });

    it("error frame carries no cause for an insert_replaced position past the replacement when nothing matches", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("x");
      const replacement = Type.bitstring("[]");
      const options = Type.list([
        Type.tuple([Type.atom("insert_replaced"), Type.integer(5)]),
      ]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
        ),
      ]);
    });

    it("error frame carries no cause for a scope not wholly inside the binary", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const replacement = Type.bitstring("x");

      const options = Type.list([
        Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(10)]),
        ]),
      ]);

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
        ),
      ]);
    });

    it("error frame carries no cause for a raising replacement function", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const options = Type.list();

      const replacement = clauseFunFixture(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("_matched")],
            guards: [],
            body: (_context) => Interpreter.raiseError("RuntimeError", "boom"),
          },
        ],
        contextFixture(),
      );

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
        ),
      ]);
    });

    it("error frame carries the badopt cause for a replacement function that throws :badopt", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const options = Type.list();
      const replacement = syncFunFixture(["_matched"], (_context) =>
        Erlang["throw/1"](Type.atom("badopt")),
      );

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
          "badopt",
        ),
      ]);
    });

    it("passes on Hologram's own misuse error", () => {
      const replacement = syncFunFixture(["_matched"], (_context) =>
        Interpreter.raiseMisuseError("my message"),
      );

      assertBoxedError(
        () =>
          replace(
            Type.bitstring("abc"),
            Type.bitstring("b"),
            replacement,
            Type.list(),
          ),
        "Hologram.MisuseError",
        "my message",
      );
    });

    it("raises ArgumentError if the replacement function throws a misuse error struct", () => {
      const replacement = syncFunFixture(["_matched"], (_context) =>
        Erlang["throw/1"](
          Type.errorStruct("Hologram.MisuseError", "my message"),
        ),
      );

      assertBoxedError(
        () =>
          replace(
            Type.bitstring("abc"),
            Type.bitstring("b"),
            replacement,
            Type.list(),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("error frame carries no cause for a replacement function that exits with :badopt", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const options = Type.list();
      const replacement = syncFunFixture(["_matched"], (_context) =>
        Erlang["exit/1"](Type.atom("badopt")),
      );

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
        ),
      ]);
    });

    it("error frame carries no cause for a replacement function that returns a term that isn't iodata", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");
      const options = Type.list();
      const replacement = syncFunFixture(["_matched"], (_context) =>
        Type.atom("foo"),
      );

      let caught;

      try {
        replace(subject, pattern, replacement, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, options]),
        ),
      ]);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server fails this way.
    it("passes on a JavaScript failure when joining the result", () => {
      const fun = syncFunFixture(["_matched"], (_context) =>
        Bitstring.fromText("x"),
      );

      const failure = new RangeError("Array buffer allocation failed");
      const stub = sinon.stub(Bitstring, "concat").throws(failure);
      let caught;

      try {
        replace(
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        );
      } catch (e) {
        caught = e;
      } finally {
        stub.restore();
      }

      assert.strictEqual(caught, failure);
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["matched"], (_context) =>
        Bitstring.fromText("x"),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Binary["replace/4"](
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        ),
      );
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("passes on the can't-wait error a callback inside the fun raises", () => {
      const inner = waitingFunFixture(["matched"], (_context) =>
        Bitstring.fromText("x"),
      );

      const fun = syncFunFixture(["matched"], (_context) =>
        Interpreter.raiseCallbackCantWaitError(
          Promise.resolve(),
          inner,
          null,
          0,
        ),
      );

      assertCallbackCantWaitError(() =>
        Erlang_Binary["replace/4"](
          Bitstring.fromText("abc"),
          Bitstring.fromText("b"),
          fun,
          Type.list(),
        ),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("replace@async/4", () => {
    const replace = Erlang_Binary["replace@async/4"];

    const bracket = (context) =>
      Bitstring.fromText("[" + Bitstring.toText(context.vars.matched) + "]");

    const subject = Bitstring.fromText("abcabc");
    const pattern = Bitstring.fromText("b");
    const global = Type.list([Type.atom("global")]);

    // The calls log with each match as text, since how a match keeps its
    // bytes is not part of what it is.
    const callTexts = (calls) =>
      calls.map(([event, matched]) => [event, Bitstring.toText(matched)]);

    it("replaces with a binary", async () => {
      const result = await replace(
        subject,
        pattern,
        Bitstring.fromText("X"),
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromText("aXcaXc"));
    });

    it("replaces with a callback that returns a value", async () => {
      const replacement = syncFunFixture(["matched"], bracket);
      const result = await replace(subject, pattern, replacement, Type.list());

      assertBoxedStrictEqual(result, Bitstring.fromText("a[b]cabc"));
    });

    it("waits for each callback that returns a promise", async () => {
      const calls = [];
      const replacement = asyncFunFixture(["matched"], bracket, calls);
      const result = await replace(subject, pattern, replacement, global);

      assertBoxedStrictEqual(result, Bitstring.fromText("a[b]ca[b]c"));

      assert.deepStrictEqual(callTexts(calls), callsInOrder(["b", "b"]));
    });

    it("passes each match to its callback in order", async () => {
      const matches = [];

      const replacement = asyncFunFixture(["matched"], (context) => {
        matches.push(Bitstring.toText(context.vars.matched));
        return Bitstring.fromText(String(matches.length));
      });

      const result = await replace(
        Bitstring.fromText("a-b-c"),
        Type.list([Bitstring.fromText("a"), Bitstring.fromText("c")]),
        replacement,
        global,
      );

      assert.deepStrictEqual(matches, ["a", "c"]);
      assertBoxedStrictEqual(result, Bitstring.fromText("1-b-2"));
    });

    it("calls a compiled callback once per match", async () => {
      const matches = [];

      const replacement = Type.compiledFunction(
        Type.atom("m"),
        "-f/0-fun-0-",
        1,
        0,
        1,
        [],
        (matched) => {
          matches.push(Bitstring.toText(matched));
          return Bitstring.fromText("X");
        },
      );

      const result = await replace(
        Bitstring.fromText("a-b-c"),
        Bitstring.fromText("-"),
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromText("aXbXc"));
      assert.deepStrictEqual(matches, ["-", "-"]);
    });

    it("replaces with a capture", async () => {
      defineFunctionFixture("Aaa.Bbb", "my_fun", 1, "public", [
        {
          params: (_context) => [Type.variablePattern("matched")],
          guards: [],
          body: bracket,
        },
      ]);

      const replacement = Interpreter.buildFunctionCapture(
        Type.alias("Aaa.Bbb"),
        Type.atom("my_fun"),
        1,
      );

      try {
        const result = await replace(subject, pattern, replacement, global);

        assertBoxedStrictEqual(result, Bitstring.fromText("a[b]ca[b]c"));
      } finally {
        delete globalThis.Elixir_Aaa_Bbb;
      }
    });

    it("doesn't call the callback when nothing matches", async () => {
      const calls = [];
      const replacement = asyncFunFixture(["matched"], bracket, calls);

      const result = await replace(
        subject,
        Bitstring.fromText("x"),
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, subject);
      assert.deepStrictEqual(calls, []);
    });

    it("accepts a list with the matched part and a byte from the callback", async () => {
      const replacement = asyncFunFixture(["matched"], (context) => {
        const matched = context.vars.matched;
        return Type.list([matched, Type.integer(122)]);
      });
      const result = await replace(
        Bitstring.fromText("abc"),
        pattern,
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 98, 122, 99]));
    });

    it("accepts nested lists from the callback", async () => {
      const replacement = asyncFunFixture(["matched"], (context) => {
        const matched = context.vars.matched;
        return Type.list([
          Type.list([Type.integer(122), Type.list([matched])]),
          Type.integer(122),
        ]);
      });
      const result = await replace(
        Bitstring.fromText("abc"),
        pattern,
        replacement,
        global,
      );

      assertBoxedStrictEqual(
        result,
        Bitstring.fromBytes([97, 122, 98, 122, 99]),
      );
    });

    it("accepts an improper list that ends with a binary from the callback", async () => {
      const replacement = asyncFunFixture(["matched"], (context) => {
        const matched = context.vars.matched;
        return Type.improperList([Type.integer(122), matched]);
      });
      const result = await replace(
        Bitstring.fromText("abc"),
        pattern,
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 122, 98, 99]));
    });

    it("accepts an empty list from the callback", async () => {
      const replacement = asyncFunFixture(["_matched"], (_context) =>
        Type.list(),
      );
      const result = await replace(
        Bitstring.fromText("abc"),
        pattern,
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 99]));
    });

    it("accepts a bare byte from the callback", async () => {
      const replacement = asyncFunFixture(["_matched"], (_context) =>
        Type.integer(5),
      );
      const result = await replace(
        Bitstring.fromText("abc"),
        pattern,
        replacement,
        global,
      );

      assertBoxedStrictEqual(result, Bitstring.fromBytes([97, 5, 99]));
    });

    it("raises ArgumentError if the callback resolves to a bitstring", async () => {
      const replacement = asyncFunFixture(["_matched"], (_context) =>
        Type.bitstring([1, 0, 1]),
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("raises ArgumentError if the callback resolves to an integer that isn't a byte", async () => {
      const replacement = asyncFunFixture(["_matched"], (_context) =>
        Type.integer(300),
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("raises ArgumentError if the callback resolves to an improper list that ends with an atom", async () => {
      const replacement = asyncFunFixture(["matched"], (context) => {
        const matched = context.vars.matched;
        return Type.improperList([matched, Type.atom("foo")]);
      });

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("raises ArgumentError if the callback resolves to a list with an integer that isn't a byte", async () => {
      const replacement = asyncFunFixture(["matched"], (context) => {
        const matched = context.vars.matched;
        return Type.list([matched, Type.integer(300)]);
      });

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("calls the callback for every match before a bad result raises", async () => {
      const calls = [];
      const replacement = asyncFunFixture(
        ["matched"],
        (_context) => atomAbc,
        calls,
      );

      await catchAsync(() => replace(subject, pattern, replacement, global));

      assert.deepStrictEqual(callTexts(calls), callsInOrder(["b", "b"]));
    });

    it("raises ArgumentError if the callback resolves to an atom", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) => atomAbc);

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("raises ArgumentError if the callback raises", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) =>
        Interpreter.raiseError("RuntimeError", "boom"),
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("calls a raising compiled callback once", async () => {
      let callCount = 0;

      const replacement = Type.compiledFunction(
        Type.atom("m"),
        "-f/0-fun-0-",
        1,
        0,
        1,
        [],
        (_matched) => {
          callCount++;
          return Interpreter.raiseError("RuntimeError", "boom");
        },
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );

      assert.equal(callCount, 1);
    });

    it("passes on the can't-wait error a callback inside the callback raises", async () => {
      const inner = asyncFunFixture(["matched"], bracket);

      const replacement = asyncFunFixture(["matched"], (_context) =>
        Interpreter.raiseCallbackCantWaitError(
          Promise.resolve(),
          inner,
          null,
          0,
        ),
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in MyModule",
          "it was called from code that can't wait for it",
        ),
      );
    });

    it("raises ArgumentError if the callback throws a misuse error struct", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) =>
        Erlang["throw/1"](
          Type.errorStruct("Hologram.MisuseError", "my message"),
        ),
      );

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, global),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );
    });

    it("passes on a JavaScript failure when joining the result", async () => {
      const calls = [];

      const fun = asyncFunFixture(
        ["matched"],
        (_context) => Bitstring.fromText("x"),
        calls,
      );

      const failure = new RangeError("Array buffer allocation failed");

      // The first join is of the run that only lists the matches
      const stub = sinon.stub(Bitstring, "concat").callThrough();
      stub.onSecondCall().throws(failure);

      let caught;

      try {
        caught = await catchAsync(() =>
          replace(
            Bitstring.fromText("abc"),
            Bitstring.fromText("b"),
            fun,
            Type.list(),
          ),
        );
      } finally {
        stub.restore();
      }

      assert.strictEqual(caught, failure);
      assert.equal(calls.length, 2);
    });

    it("stops calling the callback after the one that raises", async () => {
      const calls = [];

      const replacement = asyncFunFixture(
        ["matched"],
        (_context) => Interpreter.raiseError("RuntimeError", "boom"),
        calls,
      );

      await catchAsync(() => replace(subject, pattern, replacement, global));

      assert.deepStrictEqual(callTexts(calls), callsInOrder(["b"]));
    });

    it("raises ArgumentError without calling the callback if the options are invalid", async () => {
      const calls = [];
      const replacement = asyncFunFixture(["matched"], bracket, calls);

      await assertBoxedErrorAsync(
        () => replace(subject, pattern, replacement, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid options"),
      );

      assert.deepStrictEqual(calls, []);
    });

    it("error frame carries the callback for a raise before any call of it", async () => {
      const replacement = asyncFunFixture(["matched"], bracket);
      const caught = await catchAsync(() =>
        replace(subject, pattern, replacement, atomAbc),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, atomAbc]),
          "badopt",
        ),
      ]);
    });

    it("error frame carries the callback for a callback that resolves to a term that isn't iodata", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) => atomAbc);

      const caught = await catchAsync(() =>
        replace(subject, pattern, replacement, global),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, global]),
        ),
      ]);
    });

    it("error frame carries the callback for a raising callback", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) =>
        Interpreter.raiseError("RuntimeError", "boom"),
      );

      const caught = await catchAsync(() =>
        replace(subject, pattern, replacement, global),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, global]),
        ),
      ]);
    });

    it("error frame carries the callback and no cause for a callback that exits with :badopt", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) =>
        Erlang["exit/1"](Type.atom("badopt")),
      );

      const caught = await catchAsync(() =>
        replace(subject, pattern, replacement, global),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, global]),
        ),
      ]);
    });

    it("error frame carries the callback and the badopt cause for a callback that throws :badopt", async () => {
      const replacement = asyncFunFixture(["matched"], (_context) =>
        Erlang["throw/1"](Type.atom("badopt")),
      );

      const caught = await catchAsync(() =>
        replace(subject, pattern, replacement, global),
      );

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "replace",
          Type.list([subject, pattern, replacement, global]),
          "badopt",
        ),
      ]);
    });
  });

  describe("split/2", () => {
    const split = Erlang_Binary["split/2"];

    it("delegates to split/3 with empty options", () => {
      const subject = Bitstring.fromText("hello world world");
      const pattern = Bitstring.fromText(" ");
      const result = split(subject, pattern);

      // Verifies default options (no :global) - splits only on first match
      assert.deepStrictEqual(
        result,
        Type.list([
          Bitstring.fromText("hello"),
          Bitstring.fromText("world world"),
        ]),
      );
    });

    it("splits on a decoded byte order mark", () => {
      const subject = Bitstring.fromBytes([97, 0xef, 0xbb, 0xbf, 98]);

      const pattern = Bitstring.fromBytes([0xef, 0xbb, 0xbf]);
      Bitstring.maybeSetTextFromBytes(pattern);

      const result = split(subject, pattern);

      assert.deepStrictEqual(
        result,
        Type.list([Bitstring.fromText("a"), Bitstring.fromText("b")]),
      );
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");

      let caught;

      try {
        split(subject, Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("split", Type.list([subject, Type.atom("bad")])),
      ]);
    });
  });

  describe("split/3", () => {
    const split = Erlang_Binary["split/3"];

    describe("with :global option", () => {
      it("splits on all occurrences with :global", () => {
        const subject = Bitstring.fromText("hello world world");
        const pattern = Bitstring.fromText(" ");
        const options = Type.list([Type.atom("global")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hello"),
            Bitstring.fromText("world"),
            Bitstring.fromText("world"),
          ]),
        );
      });

      it("splits with multiple patterns globally", () => {
        const subject = Bitstring.fromText("hello-world_test");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("_"),
        ]);

        const options = Type.list([Type.atom("global")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hello"),
            Bitstring.fromText("world"),
            Bitstring.fromText("test"),
          ]),
        );
      });

      it("handles consecutive patterns with :global", () => {
        const subject = Bitstring.fromText("a--b--c");
        const pattern = Bitstring.fromText("-");
        const options = Type.list([Type.atom("global")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("a"),
            Bitstring.fromText(""),
            Bitstring.fromText("b"),
            Bitstring.fromText(""),
            Bitstring.fromText("c"),
          ]),
        );
      });

      it("handles pattern at start, middle, and end", () => {
        const subject = Bitstring.fromText("-a-");
        const pattern = Bitstring.fromText("-");
        const options = Type.list([Type.atom("global")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText(""),
            Bitstring.fromText("a"),
            Bitstring.fromText(""),
          ]),
        );
      });

      it("handles invalid UTF-8 sequences in result with :global", () => {
        // Create binary with invalid UTF-8: [65, 255, 66] where 255 is invalid
        const subject = Bitstring.fromBytes(
          new Uint8Array([65, 32, 255, 32, 66]),
        );

        const pattern = Bitstring.fromText(" ");
        const options = Type.list([Type.atom("global")]);
        const result = split(subject, pattern, options);

        // First part: [65] - valid UTF-8 "A"
        const firstPart = Type.listToArray(result)[0];
        assert.strictEqual(Type.typeOf(firstPart), "bitstring");
        assert.strictEqual(Bitstring.cachedText(firstPart), "A");

        // Second part: [255] - invalid UTF-8, should be bytes-based
        const secondPart = Type.listToArray(result)[1];
        assert.strictEqual(Type.typeOf(secondPart), "bitstring");
        assert.strictEqual(Bitstring.cachedText(secondPart), null);
        assert.deepStrictEqual(
          Array.from(Bitstring.toBytes(secondPart)),
          [255],
        );

        // Third part: [66] - valid UTF-8 "B"
        const thirdPart = Type.listToArray(result)[2];
        assert.strictEqual(Type.typeOf(thirdPart), "bitstring");
        assert.strictEqual(Bitstring.cachedText(thirdPart), "B");
      });
    });

    describe("without :global option", () => {
      it("splits only on first occurrence without :global", () => {
        const subject = Bitstring.fromText("hello-world-test");
        const pattern = Bitstring.fromText("-");
        const options = Type.list();
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hello"),
            Bitstring.fromText("world-test"),
          ]),
        );
      });

      it("keeps a leading byte order mark", () => {
        const subject = Bitstring.fromBytes([
          0xef, 0xbb, 0xbf, 0x61, 0x2c, 0x62,
        ]);
        const pattern = Bitstring.fromText(",");
        const options = Type.list();
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("\uFEFFa"), Bitstring.fromText("b")]),
        );
      });

      it("splits with multi-byte pattern", () => {
        const subject = Bitstring.fromText("aaabbbccc");
        const pattern = Bitstring.fromText("bb");
        const options = Type.list();
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("aaa"), Bitstring.fromText("bccc")]),
        );
      });

      it("returns list with original binary when pattern not found", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("x");
        const options = Type.list();
        const result = split(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.list([Bitstring.fromText("test")]));
      });

      it("splits with multiple patterns", () => {
        const subject = Bitstring.fromText("hello-world_test");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("_"),
        ]);

        const options = Type.list();

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hello"),
            Bitstring.fromText("world_test"),
          ]),
        );
      });

      it("handles empty subject", () => {
        const subject = Bitstring.fromText("");
        const pattern = Bitstring.fromText("x");
        const options = Type.list();
        const result = split(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.list([Bitstring.fromText("")]));
      });
    });

    describe("compiled pattern behavior", () => {
      beforeEach(() => {
        ERTS.binaryPatternRegistry.clear();
      });

      it("splits using compiled Boyer-Moore pattern", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText("world");
        const compiledPattern = Erlang_Binary["compile_pattern/1"](pattern);
        const options = Type.list();

        const result = split(subject, compiledPattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("hello "), Bitstring.fromText("")]),
        );
      });

      it("splits using compiled Aho-Corasick pattern", () => {
        const subject = Bitstring.fromText("hello-world");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("o"),
        ]);

        const compiledPattern = Erlang_Binary["compile_pattern/1"](pattern);
        const options = Type.list([Type.atom("global")]);
        const result = split(subject, compiledPattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hell"),
            Bitstring.fromText(""),
            Bitstring.fromText("w"),
            Bitstring.fromText("rld"),
          ]),
        );
      });

      it("raises ArgumentError when compiled pattern data is missing", () => {
        const subject = Bitstring.fromText("hello");
        const pattern = Bitstring.fromText("ell");
        const compiledPattern = Erlang_Binary["compile_pattern/1"](pattern);
        ERTS.binaryPatternRegistry.clear();

        const options = Type.list();

        assertBoxedError(
          () => split(subject, compiledPattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });
    });

    describe("options: :trim and :trim_all", () => {
      it("applies :trim to remove trailing empties only", () => {
        const subject = Bitstring.fromText("-a-");
        const pattern = Bitstring.fromText("-");
        const options = Type.list([Type.atom("global"), Type.atom("trim")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText(""), Bitstring.fromText("a")]),
        );
      });

      it("applies :trim_all to remove all empty parts", () => {
        const subject = Bitstring.fromText("-a-");
        const pattern = Bitstring.fromText("-");
        const options = Type.list([Type.atom("global"), Type.atom("trim_all")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(result, Type.list([Bitstring.fromText("a")]));
      });

      it("returns empty list when empty subject with :trim", () => {
        const subject = Bitstring.fromText("");
        const pattern = Bitstring.fromText(" ");
        const options = Type.list([Type.atom("global"), Type.atom("trim")]);
        const result = split(subject, pattern, options);

        assert.deepStrictEqual(result, Type.list());
      });
    });

    describe("options: scope", () => {
      it("respects scope option when a match exists in the range", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(1), Type.integer(1)]),
        ]);

        const options = Type.list([scope]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("a"), Bitstring.fromText("c")]),
        );
      });

      it("returns original binary when scope excludes the pattern", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(1)]),
        ]);

        const options = Type.list([scope]);

        const result = split(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.list([Bitstring.fromText("abc")]));
      });

      it("returns original binary when scope length is zero", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(1), Type.integer(0)]),
        ]);

        const options = Type.list([scope]);

        const result = split(subject, pattern, options);

        assertBoxedStrictEqual(result, Type.list([Bitstring.fromText("abc")]));
      });

      it("works with scope and multiple patterns", () => {
        const subject = Bitstring.fromText("hello-world");

        const pattern = Type.list([
          Bitstring.fromText("-"),
          Bitstring.fromText("o"),
        ]);

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(11)]),
        ]);

        const options = Type.list([scope, Type.atom("global")]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("hell"),
            Bitstring.fromText(""),
            Bitstring.fromText("w"),
            Bitstring.fromText("rld"),
          ]),
        );
      });

      it("works with scope and :trim option", () => {
        const subject = Bitstring.fromText("a-b--");
        const pattern = Bitstring.fromText("-");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(5)]),
        ]);

        const options = Type.list([
          scope,
          Type.atom("global"),
          Type.atom("trim"),
        ]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("a"), Bitstring.fromText("b")]),
        );
      });

      it("collects trailing bytes after loop exits naturally with global split", () => {
        const subject = Bitstring.fromText("a-b-c-");
        const pattern = Bitstring.fromText("-");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(5)]),
        ]);

        const options = Type.list([scope, Type.atom("global")]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText("a"),
            Bitstring.fromText("b"),
            Bitstring.fromText("c-"),
          ]),
        );
      });

      it("collects trailing bytes when scope is exhausted in global split", () => {
        const subject = Bitstring.fromText("abcdef");
        const pattern = Bitstring.fromText("d");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(1), Type.integer(3)]),
        ]);

        const options = Type.list([scope, Type.atom("global")]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("abc"), Bitstring.fromText("ef")]),
        );
      });

      it("accepts negative scope length (reverse part)", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText(" ");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(11), Type.integer(-6)]),
        ]);

        const options = Type.list([scope]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([Bitstring.fromText("hello"), Bitstring.fromText("world")]),
        );
      });
    });

    describe("overlapping patterns", () => {
      it("with overlapping patterns, matches first found", () => {
        const subject = Bitstring.fromText("abcabc");

        const pattern = Type.list([
          Bitstring.fromText("ab"),
          Bitstring.fromText("abc"),
        ]);

        const options = Type.list([Type.atom("global")]);

        const result = split(subject, pattern, options);

        assert.deepStrictEqual(
          result,
          Type.list([
            Bitstring.fromText(""),
            Bitstring.fromText(""),
            Bitstring.fromText(""),
          ]),
        );
      });
    });

    describe("client-only behaviour", () => {
      const pattern = Bitstring.fromText("x");

      const assertReturnsSubject = (subject, options) => {
        const parts = Type.listToArray(split(subject, pattern, options));

        assert.equal(parts.length, 1);
        assert.strictEqual(parts[0], subject);
      };

      it("returns the subject itself when there is no match", () => {
        assertReturnsSubject(Bitstring.fromText("abc"), Type.list());
      });

      it("returns the subject itself when there is no match with :global", () => {
        assertReturnsSubject(
          Bitstring.fromText("abc"),
          Type.list([Type.atom("global")]),
        );
      });

      it("returns the subject itself when it's empty", () => {
        assertReturnsSubject(Bitstring.fromText(""), Type.list());
      });

      it("returns the subject itself when the scope leaves no range to search", () => {
        for (const start of [1, 3]) {
          const scope = Type.tuple([
            Type.atom("scope"),
            Type.tuple([Type.integer(start), Type.integer(0)]),
          ]);

          assertReturnsSubject(Bitstring.fromText("axc"), Type.list([scope]));

          assertReturnsSubject(
            Bitstring.fromText("axc"),
            Type.list([scope, Type.atom("global")]),
          );
        }
      });

      it("returns the subject itself when it isn't valid UTF-8", () => {
        assertReturnsSubject(Bitstring.fromBytes([97, 255, 98]), Type.list());
      });
    });

    describe("error cases", () => {
      it("raises ArgumentError when subject is not bitstring", () => {
        const subject = Type.atom("test");
        const pattern = Bitstring.fromText(" ");
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError when subject is non-binary bitstring", () => {
        const subject = Type.bitstring([1, 0, 1]);
        const pattern = Bitstring.fromText(" ");
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(1, "is a bitstring (expected a binary)"),
        );
      });

      it("raises ArgumentError when pattern is not bitstring", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.integer(123);
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is non-binary bitstring", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.bitstring([1, 0, 1]);
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is empty string", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Bitstring.fromText("");
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is empty list", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list();
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is improper list", () => {
        const subject = Bitstring.fromText("test");

        const pattern = Type.improperList([
          Bitstring.fromText("a"),
          Bitstring.fromText("b"),
        ]);

        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list with non-bitstring", () => {
        const subject = Bitstring.fromText("test");
        const pattern = Type.list([Bitstring.fromText("a"), Type.atom("b")]);
        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list with non-binary bitstring", () => {
        const subject = Bitstring.fromText("test");

        const pattern = Type.list([
          Bitstring.fromText("a"),
          Type.bitstring([1, 0, 1]),
        ]);

        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when pattern is list with empty string", () => {
        const subject = Bitstring.fromText("test");

        const pattern = Type.list([
          Bitstring.fromText("a"),
          Bitstring.fromText(""),
        ]);

        const options = Type.list();

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a valid pattern"),
        );
      });

      it("raises ArgumentError when options is not a list", () => {
        const subject = Bitstring.fromText("hello world");
        const pattern = Bitstring.fromText(" ");
        const options = Type.atom("invalid");

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError for improper list options", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const options = Type.improperList([
          Type.atom("test"),
          Type.atom("tail"),
        ]);

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError for negative scope start", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(-1), Type.integer(2)]),
        ]);

        const options = Type.list([scope]);

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError for scope start beyond subject length", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(10), Type.integer(5)]),
        ]);

        const options = Type.list([scope]);

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });

      it("raises ArgumentError for scope extending beyond subject length", () => {
        const subject = Bitstring.fromText("abc");
        const pattern = Bitstring.fromText("b");

        const scope = Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(1), Type.integer(3)]),
        ]);

        const options = Type.list([scope]);

        assertBoxedError(
          () => split(subject, pattern, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid options"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      const subject = Type.bitstring("abc");
      const options = Type.list();

      let caught;

      try {
        split(subject, Type.atom("bad"), options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame(
          "split",
          Type.list([subject, Type.atom("bad"), options]),
        ),
      ]);
    });

    it("error frame carries args and error_info for a scope not wholly inside the binary", () => {
      const subject = Type.bitstring("abc");
      const pattern = Type.bitstring("b");

      const options = Type.list([
        Type.tuple([
          Type.atom("scope"),
          Type.tuple([Type.integer(0), Type.integer(10)]),
        ]),
      ]);

      let caught;

      try {
        split(subject, pattern, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        binaryErrorFrame("split", Type.list([subject, pattern, options])),
      ]);
    });
  });
});
