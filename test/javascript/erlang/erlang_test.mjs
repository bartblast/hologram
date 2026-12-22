"use strict";

import {createHash} from "node:crypto";

import {
  assert,
  assertBoxedError,
  assertBoxedErrorAsync,
  assertBoxedFalse,
  assertBoxedStrictEqual,
  assertBoxedTrue,
  assertCallbackCantWaitError,
  asyncFunFixture,
  waitingFunFixture,
  buildArgumentErrorMsg,
  buildBadArityErrorMsg,
  buildBadFunctionErrorMsg,
  buildBadMapErrorMsg,
  buildCantWaitErrorMsg,
  buildErlangErrorMsg,
  buildKeyErrorMsg,
  buildMultiArgumentErrorMsg,
  buildUndefinedFunctionErrorMsg,
  contextFixture,
  DEEP_NESTING,
  deepIolistFixture,
  deepTermFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
  sinon,
  syncFunFixture,
} from "../support/helpers.mjs";

import {defineModule1Fixture as defineErlangModule1Fixture} from "../support/fixtures/ex_js_consistency/erlang/module_1.mjs";
import {defineModule3Fixture as defineErlangModule3Fixture} from "../support/fixtures/ex_js_consistency/erlang/module_3.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Deserializer from "../../../assets/js/deserializer.mjs";
import Erlang from "../../../assets/js/erlang/erlang.mjs";
import Erlang_Lists from "../../../assets/js/erlang/lists.mjs";
import Erlang_Os from "../../../assets/js/erlang/os.mjs";
import Erlang_Zlib from "../../../assets/js/erlang/zlib.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import HologramInterpreterError from "../../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ProcessExit from "../../../assets/js/errors/process_exit.mjs";
import Scheduler from "../../../assets/js/erts/scheduler.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();
defineErlangModule1Fixture();
defineErlangModule3Fixture();

const atomA = Type.atom("a");
const atomAbc = Type.atom("abc");
const atomB = Type.atom("b");
const atomC = Type.atom("c");
const atomX = Type.atom("x");
const float1 = Type.float(1.0);
const float2 = Type.float(2.0);
const float3 = Type.float(3.0);
const float5 = Type.float(5.0);
const float6 = Type.float(6.0);
const integer0 = Type.integer(0);
const integer1 = Type.integer(1);
const integer2 = Type.integer(2);
const integer3 = Type.integer(3);
const integer4 = Type.integer(4);
const integer5 = Type.integer(5);
const integer6 = Type.integer(6);
const integer10 = Type.integer(10);
const integer11 = Type.integer(11);
const integer15 = Type.integer(15);
const integer16 = Type.integer(16);
const integer36 = Type.integer(36);
const integer123 = Type.integer(123);
const list1 = Type.list([integer1, integer2]);
const list2 = Type.list([integer1, integer3]);
const listWithDifferentFloat = Type.list([float2]);
const listWithFloat = Type.list([float1]);
const listWithInteger = Type.list([integer1]);

const mapA1 = Type.map([[atomA, integer1]]);

const mapA1B2 = Type.map([
  [atomA, integer1],
  [atomB, integer2],
]);

const mapA1Float = Type.map([[atomA, float1]]);

const mapB1 = Type.map([[atomB, integer1]]);

const mapWithFloatKey = Type.map([[float1, atomX]]);
const mapWithIntegerKey = Type.map([[integer1, atomX]]);
const mapWithNegativeZeroKey = Type.map([[Type.float(-0.0), integer1]]);
const mapWithPositiveZeroKey = Type.map([[Type.float(0.0), integer1]]);

const nestedListWithFloat = Type.list([listWithFloat]);
const nestedListWithInteger = Type.list([listWithInteger]);

const pid1 = Type.pid("my_node@my_host", [11, 111, 0]);
const pid2 = Type.pid("my_node@my_host", [11, 112, 0]);
const tuple2 = Type.tuple([Type.integer(1), Type.integer(2)]);
const tuple3 = Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]);
const tupleWithFloat = Type.tuple([float1]);
const tupleWithInteger = Type.tuple([integer1]);

// Runs the spawned process next to another one, and checks that only the spawned one fails, with
// the given error. For tests that stub console.error, which a failed process logs its error with.
function assertFailsOnlySpawned(pid, errorType, errorMessage) {
  const process = Scheduler.lookup(pid);
  const otherProcess = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);

  Scheduler.run();

  assert.strictEqual(process.status, "failed");
  assert.strictEqual(otherProcess.status, "done");
  sinon.assert.calledOnce(console.error);

  assertBoxedError(
    () => {
      throw process.error;
    },
    errorType,
    errorMessage,
  );
}

// Returns a fresh caller frame for :erlang.error/1,2,3 raising-frame tests -
// fresh, because the tested code copies and augments frames and the tests
// assert the original is left untouched.
function buildCallerFrame() {
  return {
    module: "MyModule",
    moduleIsAtom: false,
    function: "my_fun",
    arityOrArgs: 2,
    file: "lib/my_module.ex",
    line: 11,
    errorInfo: null,
  };
}

// The raising frame that the raiser ["my_module", "my_fun", 2] gives.
function buildRaiserFrame() {
  return {
    module: "my_module",
    moduleIsAtom: true,
    function: "my_fun",
    arityOrArgs: 2,
    file: null,
    line: null,
    errorInfo: null,
  };
}

// A frame of the caller of a port, hidden as a tail call to it hides it.
function buildFrame(module, functionName, hidden = false) {
  return {
    module,
    function: functionName,
    arityOrArgs: 1,
    file: null,
    line: null,
    errorInfo: null,
    hidden,
  };
}

// The port wrapped the way a bundle registers it, so it pushes a frame of its
// own while frame tracking is on.
function wrapPort(functionName, arity) {
  return Interpreter.defineErlangFunction(
    "erlang",
    functionName,
    arity,
    Erlang[`${functionName}/${arity}`],
    false,
  );
}

// Runs the function and returns what it raised.
function catchError(fun) {
  try {
    fun();
  } catch (error) {
    return error;
  }

  assert.fail("nothing was raised");
}

// A compiled fun of arity 1 restored before its code was there.
function pendingFunFixture(module) {
  return Type.compiledFunction(
    Type.atom(module),
    "-my_fun/0-fun-0-",
    1,
    0,
    12345,
    [Type.atom("a")],
    Interpreter.PENDING_LAMBDA,
  );
}

// Defines :spawn_test.pause/<arity>, a function that can pause: it waits, then returns its args and
// the value it's resumed with in a tuple.
function definePausableFixture(arity) {
  const x = Scheduler.state.x;

  return Interpreter.definePausableFunction(
    "spawn_test",
    "pause",
    arity,
    () => {
      const args = x.slice(0, arity);

      return Scheduler.pause(() => {
        x[0] = Type.tuple([...args, x[0]]);
        return Scheduler.state.stack.pop();
      });
    },
  );
}

// Registers a lambda that returns its arg and env value in a tuple.
function defineLambdaFixture(module, oldUniq) {
  Interpreter.defineCompiledLambda(
    module,
    "-my_fun/0-fun-0-",
    2,
    0,
    oldUniq,
    (...args) => Type.tuple(args),
  );
}

// Runs the function from an empty call stack with frame tracking on, and
// returns what it raised.
function raiseWithFrames(fun) {
  globalThis.Hologram.config.stacktraces = true;

  try {
    fun();
  } catch (error) {
    return error;
  } finally {
    globalThis.Hologram.config.stacktraces = false;
    CallStack.reset();
  }

  assert.fail("nothing was raised");
}

// Calls the port with the args from my_module:my_fun/1, with frames tracked for it and for the private
// port that raises for it, and checks that the trace names the port once, above its caller.
function assertPortOnceInTrace(functionName, args, privateName, privateArity) {
  const privateKey = `${privateName}/${privateArity}`;
  const privatePort = Erlang[privateKey];
  const callerFrame = buildFrame("my_module", "my_fun");

  Erlang[privateKey] = wrapPort(privateName, privateArity);

  let error;

  try {
    error = raiseWithFrames(() => {
      CallStack.push(callerFrame);
      wrapPort(functionName, args.length)(...args);
    });
  } finally {
    Erlang[privateKey] = privatePort;
  }

  assert.deepStrictEqual(
    error.stacktrace.map((frame) => frame.function),
    [functionName, "my_fun"],
  );

  assert.deepStrictEqual(error.stacktrace[0].arityOrArgs, Type.list(args));
  assert.equal(error.stacktrace[1], callerFrame);
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/erlang_test.exs
// Always update both together.

function ertsErrorFrame(functionName, args, cause = null) {
  const errorInfoData = [[Type.atom("module"), Type.atom("erl_erts_errors")]];

  if (cause !== null) {
    errorInfoData.push([Type.atom("cause"), Type.atom(cause)]);
  }

  return {
    module: "erlang",
    function: functionName,
    arityOrArgs: args,
    file: null,
    line: null,
    errorInfo: Type.map(errorInfoData),
  };
}

describe("Erlang", () => {
  const clientCreationBytes = [24, 16, 8, 0].map(
    (shift) => (ERTS.nodeTable.clientCreation >>> shift) & 255,
  );

  const closedPort = Type.port(ERTS.nodeTable.CLIENT_NODE, [
    99999,
    ERTS.nodeTable.clientCreation,
  ]);
  const dataAbc = Type.bitstring("abc");
  const otherCreationPort = Type.port(ERTS.nodeTable.CLIENT_NODE, [5, 7]);
  const remotePort = Type.port("a@host", [5, 7]);
  const unknownName = Type.atom("nosuch_hologram");

  describe("_convert_native_time/2", () => {
    const convertNativeTime = Erlang["_convert_native_time/2"];

    const units = [
      ["nanosecond", 1_234_567_890_123n],
      ["nano_seconds", 1_234_567_890_123n],
      ["native", 1_234_567_890_123n],
      ["perf_counter", 1_234_567_890_123n],
      ["microsecond", 1_234_567_890n],
      ["micro_seconds", 1_234_567_890n],
      ["millisecond", 1_234_567n],
      ["milli_seconds", 1_234_567n],
      ["second", 1_234n],
      ["seconds", 1_234n],
    ];

    for (const [unit, expected] of units) {
      it(`converts to the ${unit} unit`, () => {
        assertBoxedStrictEqual(
          convertNativeTime(Type.integer(1_234_567_890_123n), Type.atom(unit)),
          Type.integer(expected),
        );
      });
    }

    it("converts to an integer unit, in parts per second", () => {
      assertBoxedStrictEqual(
        convertNativeTime(Type.integer(1_999_999_999n), Type.integer(60)),
        Type.integer(119),
      );
    });

    it("rounds a negative time down", () => {
      assertBoxedStrictEqual(
        convertNativeTime(Type.integer(-1_500_000_000n), Type.atom("second")),
        Type.integer(-2),
      );
    });

    it("keeps a negative time that is a whole number of units", () => {
      assertBoxedStrictEqual(
        convertNativeTime(Type.integer(-2_000_000_000n), Type.atom("second")),
        Type.integer(-2),
      );
    });

    it("zero", () => {
      assertBoxedStrictEqual(
        convertNativeTime(Type.integer(0), Type.atom("second")),
        Type.integer(0),
      );
    });
  });

  // The expected bytes are what :erlang.term_to_binary/1,2 gives on OTP 29.2.
  describe("_encode_external_term/2", () => {
    const decode = (bytes) =>
      Erlang["binary_to_term/1"](Bitstring.fromBytes(bytes));

    const encode = (term, opts = {}) =>
      Erlang["_encode_external_term/2"](term, opts);

    const assertEncoded = (term, expected, opts) =>
      assert.deepStrictEqual(encode(term, opts), Uint8Array.from(expected));

    // The node atom of the identifiers the browser makes, "hologram_client".
    const clientNodeBytes = [
      119, 15, 104, 111, 108, 111, 103, 114, 97, 109, 95, 99, 108, 105, 101,
      110, 116,
    ];

    // Comparing large arrays with deepStrictEqual is slow.
    const assertLargeEncoded = (term, expected) =>
      assert.isTrue(Buffer.from(expected).equals(encode(term)));

    describe("integers", () => {
      it("0", () => {
        assertEncoded(Type.integer(0), [131, 97, 0]);
      });

      it("255", () => {
        assertEncoded(Type.integer(255), [131, 97, 255]);
      });

      it("256", () => {
        assertEncoded(Type.integer(256), [131, 98, 0, 0, 1, 0]);
      });

      it("-1", () => {
        assertEncoded(Type.integer(-1), [131, 98, 255, 255, 255, 255]);
      });

      it("2^31 - 1", () => {
        assertEncoded(Type.integer(2 ** 31 - 1), [131, 98, 127, 255, 255, 255]);
      });

      it("2^31", () => {
        assertEncoded(Type.integer(2 ** 31), [131, 110, 4, 0, 0, 0, 0, 128]);
      });

      it("-2^31", () => {
        assertEncoded(Type.integer(-(2 ** 31)), [131, 98, 128, 0, 0, 0]);
      });

      it("-2^31 - 1", () => {
        assertEncoded(
          Type.integer(-(2 ** 31) - 1),
          [131, 110, 4, 1, 1, 0, 0, 128],
        );
      });

      it("2^53, the first integer held as a BigInt", () => {
        assertEncoded(
          Type.integer(2n ** 53n),
          [131, 110, 7, 0, 0, 0, 0, 0, 0, 0, 32],
        );
      });

      it("-2^64", () => {
        assertEncoded(
          Type.integer(-(2n ** 64n)),
          [131, 110, 9, 1, 0, 0, 0, 0, 0, 0, 0, 0, 1],
        );
      });

      it("an odd number of hex digits", () => {
        assertEncoded(
          Type.integer(0x1234567890abcdef0n),
          [131, 110, 9, 0, 240, 222, 188, 10, 137, 103, 69, 35, 1],
        );
      });

      it("magnitude of 255 bytes", () => {
        assertEncoded(Type.integer(2n ** 2040n - 1n), [
          131,
          110,
          255,
          0,
          ...new Array(255).fill(255),
        ]);
      });

      it("magnitude of 256 bytes", () => {
        assertEncoded(Type.integer(2n ** 2040n), [
          131,
          111,
          0,
          0,
          1,
          0,
          0,
          ...new Array(255).fill(0),
          1,
        ]);
      });

      it("negative, magnitude of 256 bytes", () => {
        assertEncoded(Type.integer(1n - 2n ** 2048n), [
          131,
          111,
          0,
          0,
          1,
          0,
          1,
          ...new Array(256).fill(255),
        ]);
      });
    });

    describe("floats", () => {
      it("1.5", () => {
        assertEncoded(Type.float(1.5), [131, 70, 63, 248, 0, 0, 0, 0, 0, 0]);
      });

      it("0.0", () => {
        assertEncoded(Type.float(0.0), [131, 70, 0, 0, 0, 0, 0, 0, 0, 0]);
      });

      it("-0.0", () => {
        assertEncoded(Type.float(-0.0), [131, 70, 128, 0, 0, 0, 0, 0, 0, 0]);
      });

      it("the largest one", () => {
        assertEncoded(
          Type.float(Number.MAX_VALUE),
          [131, 70, 127, 239, 255, 255, 255, 255, 255, 255],
        );
      });

      it("the smallest positive one", () => {
        assertEncoded(
          Type.float(Number.MIN_VALUE),
          [131, 70, 0, 0, 0, 0, 0, 0, 0, 1],
        );
      });
    });

    describe("atoms", () => {
      it("ASCII name", () => {
        assertEncoded(atomAbc, [131, 119, 3, 97, 98, 99]);
      });

      it("empty name", () => {
        assertEncoded(Type.atom(""), [131, 119, 0]);
      });

      it("module alias", () => {
        assertEncoded(
          Type.alias("Enum"),
          [131, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109],
        );
      });

      it("name with multi-byte characters", () => {
        assertEncoded(
          Type.atom("zażółć"),
          [131, 119, 10, 122, 97, 197, 188, 195, 179, 197, 130, 196, 135],
        );
      });

      it("name with a character outside the BMP", () => {
        assertEncoded(Type.atom("😀"), [131, 119, 4, 240, 159, 152, 128]);
      });

      it("name of 255 bytes", () => {
        assertEncoded(Type.atom("a".repeat(255)), [
          131,
          119,
          255,
          ...new Array(255).fill(97),
        ]);
      });

      it("name of 256 bytes", () => {
        assertEncoded(Type.atom("ż".repeat(128)), [
          131,
          118,
          1,
          0,
          ...new Array(128).fill([197, 188]).flat(),
        ]);
      });

      it("the same atom twice", () => {
        assertEncoded(
          Type.tuple([atomA, atomB, atomA]),
          [131, 104, 3, 119, 1, 97, 119, 1, 98, 119, 1, 97],
        );
      });
    });

    describe("lists", () => {
      it("empty", () => {
        assertEncoded(Type.list(), [131, 106]);
      });

      it("only integers from 0 to 255", () => {
        assertEncoded(
          Type.list([Type.integer(0), Type.integer(97), Type.integer(255)]),
          [131, 107, 0, 3, 0, 97, 255],
        );
      });

      it("with an integer over 255", () => {
        assertEncoded(
          Type.list([Type.integer(1), Type.integer(256)]),
          [131, 108, 0, 0, 0, 2, 97, 1, 98, 0, 0, 1, 0, 106],
        );
      });

      it("with a negative integer", () => {
        assertEncoded(
          Type.list([Type.integer(1), Type.integer(-1)]),
          [131, 108, 0, 0, 0, 2, 97, 1, 98, 255, 255, 255, 255, 106],
        );
      });

      it("with a float that equals a byte", () => {
        assertEncoded(
          Type.list([integer1, float1]),
          [131, 108, 0, 0, 0, 2, 97, 1, 70, 63, 240, 0, 0, 0, 0, 0, 0, 106],
        );
      });

      it("65535 bytes", () => {
        assertLargeEncoded(Type.list(new Array(65535).fill(Type.integer(7))), [
          131,
          107,
          255,
          255,
          ...new Array(65535).fill(7),
        ]);
      });

      it("65536 bytes", () => {
        assertLargeEncoded(Type.list(new Array(65536).fill(Type.integer(7))), [
          131,
          108,
          0,
          1,
          0,
          0,
          ...new Array(65536).fill([97, 7]).flat(),
          106,
        ]);
      });

      it("improper, only bytes", () => {
        assertEncoded(
          Type.improperList([integer1, integer2]),
          [131, 108, 0, 0, 0, 1, 97, 1, 97, 2],
        );
      });

      it("improper, several heads", () => {
        assertEncoded(
          Type.improperList([integer1, integer2, atomA]),
          [131, 108, 0, 0, 0, 2, 97, 1, 97, 2, 119, 1, 97],
        );
      });

      it("nested 100,000 deep", () => {
        let term = Type.list();

        for (let i = 0; i < 100_000; i++) {
          term = Type.list([term]);
        }

        assertLargeEncoded(term, [
          131,
          ...new Array(100_000).fill([108, 0, 0, 0, 1]).flat(),
          106,
          ...new Array(100_000).fill(106),
        ]);
      });
    });

    describe("tuples", () => {
      it("empty", () => {
        assertEncoded(Type.tuple(), [131, 104, 0]);
      });

      it("with elements", () => {
        assertEncoded(
          Type.tuple([integer1, atomA]),
          [131, 104, 2, 97, 1, 119, 1, 97],
        );
      });

      it("255 elements", () => {
        assertEncoded(Type.tuple(new Array(255).fill(integer1)), [
          131,
          104,
          255,
          ...new Array(255).fill([97, 1]).flat(),
        ]);
      });

      it("256 elements", () => {
        assertEncoded(Type.tuple(new Array(256).fill(integer1)), [
          131,
          105,
          0,
          0,
          1,
          0,
          ...new Array(256).fill([97, 1]).flat(),
        ]);
      });

      it("is left unchanged", () => {
        const term = Type.tuple([integer1, Type.tuple([atomA])]);
        encode(term);

        assertBoxedStrictEqual(
          term,
          Type.tuple([integer1, Type.tuple([atomA])]),
        );
      });
    });

    describe("maps", () => {
      it("empty", () => {
        assertEncoded(Type.map(), [131, 116, 0, 0, 0, 0]);
      });

      it("keys of many types, put in another order than the BEAM's", () => {
        // %{[1] => {1}, {1} => "t", :k => nil, "z" => 1, 10 => 2, 3 => 4}
        const term = Type.map([
          [Type.list([integer1]), Type.tuple([integer1])],
          [Type.tuple([integer1]), Type.bitstring("t")],
          [Type.atom("k"), Type.nil()],
          [Type.bitstring("z"), integer1],
          [integer10, integer2],
          [integer3, integer4],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 6, 97, 3, 97, 4, 97, 10, 97, 2, 119, 1, 107, 119,
            3, 110, 105, 108, 104, 1, 97, 1, 109, 0, 0, 0, 1, 116, 107, 0, 1, 1,
            104, 1, 97, 1, 109, 0, 0, 0, 1, 122, 97, 1,
          ],
        );
      });

      it("nested", () => {
        // %{1 => :x, 2.0 => [], "b" => %{a: 1}}
        const term = Type.map([
          [integer1, atomX],
          [float2, Type.list()],
          [Type.bitstring("b"), mapA1],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 3, 97, 1, 119, 1, 120, 70, 64, 0, 0, 0, 0, 0, 0,
            0, 106, 109, 0, 0, 0, 1, 98, 116, 0, 0, 0, 1, 119, 1, 97, 97, 1,
          ],
        );
      });

      // The order of the pairs differs from the BEAM's here, see PersistentMap.
      it("over 32 keys", () => {
        const term = Type.map(
          Array.from({length: 1000}, (_, i) => [
            Type.integer(i),
            Type.tuple([Type.integer(i)]),
          ]),
        );

        const bytes = encode(term);

        assert.deepStrictEqual(
          bytes.slice(0, 6),
          Uint8Array.from([131, 116, 0, 0, 3, 232]),
        );

        assertBoxedStrictEqual(decode(bytes), term);
      });
    });

    describe("bitstrings", () => {
      it("empty binary", () => {
        assertEncoded(Type.bitstring(""), [131, 109, 0, 0, 0, 0]);
      });

      it("binary created from text", () => {
        assertEncoded(
          Type.bitstring("abc"),
          [131, 109, 0, 0, 0, 3, 97, 98, 99],
        );
      });

      it("binary that isn't valid UTF-8", () => {
        assertEncoded(
          Bitstring.fromBytes([255, 0]),
          [131, 109, 0, 0, 0, 2, 255, 0],
        );
      });

      it("under 1 byte", () => {
        assertEncoded(Type.bitstring([1, 0, 1]), [131, 77, 0, 0, 0, 1, 3, 160]);
      });

      it("bytes and leftover bits", () => {
        assertEncoded(
          Bitstring.fromBytes([1, 2, 6], 7),
          [131, 77, 0, 0, 0, 3, 7, 1, 2, 6],
        );
      });

      it("part of a binary, at a byte boundary", () => {
        assertEncoded(
          Bitstring.takeChunk(Type.bitstring("xabcx"), 8, 24),
          [131, 109, 0, 0, 0, 3, 97, 98, 99],
        );
      });

      it("part of a binary, at a bit offset, whole bytes", () => {
        assertEncoded(
          Bitstring.takeChunk(Bitstring.fromBytes([0xab, 0xcd, 0xef]), 4, 16),
          [131, 109, 0, 0, 0, 2, 188, 222],
        );
      });

      it("part of a binary, at a bit offset, with leftover bits", () => {
        assertEncoded(
          Bitstring.takeChunk(Bitstring.fromBytes([0xab, 0xcd, 0xef]), 4, 20),
          [131, 77, 0, 0, 0, 3, 4, 188, 222, 240],
        );
      });
    });

    describe("PIDs", () => {
      it("of another node", () => {
        assertEncoded(
          Type.pid("a@host", [0xffffffff, 0xfffffffe, 0xfffffffd]),
          [
            131, 88, 119, 6, 97, 64, 104, 111, 115, 116, 255, 255, 255, 255,
            255, 255, 255, 254, 255, 255, 255, 253,
          ],
        );
      });

      it("of the client node", () => {
        assertEncoded(
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [
            1,
            2,
            ERTS.nodeTable.clientCreation,
          ]),
          [
            131,
            88,
            ...clientNodeBytes,
            0,
            0,
            0,
            1,
            0,
            0,
            0,
            2,
            ...clientCreationBytes,
          ],
        );
      });
    });

    describe("ports", () => {
      it("of another node", () => {
        assertEncoded(
          Type.port("a@host", [5, 1]),
          [
            131, 120, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 0, 0, 0, 0,
            5, 0, 0, 0, 1,
          ],
        );
      });

      it("of the client node", () => {
        assertEncoded(
          Type.port(ERTS.nodeTable.CLIENT_NODE, [
            5,
            ERTS.nodeTable.clientCreation,
          ]),
          [
            131,
            120,
            ...clientNodeBytes,
            ...[0, 0, 0, 0, 0, 0, 0, 5],
            ...clientCreationBytes,
          ],
        );
      });

      it("the largest id held as a number", () => {
        assertEncoded(
          Type.port("a@host", [Number.MAX_SAFE_INTEGER, 1]),
          [
            131, 120, 119, 6, 97, 64, 104, 111, 115, 116, 0, 31, 255, 255, 255,
            255, 255, 255, 0, 0, 0, 1,
          ],
        );
      });

      it("64-bit id, held as a BigInt", () => {
        assertEncoded(
          Type.port("a@host", [0xfffffffffffffffen, 1]),
          [
            131, 120, 119, 6, 97, 64, 104, 111, 115, 116, 255, 255, 255, 255,
            255, 255, 255, 254, 0, 0, 0, 1,
          ],
        );
      });
    });

    describe("references", () => {
      it("of another node", () => {
        assertEncoded(
          Type.reference("a@host", 1, [1, 2, 0xffffffff]),
          [
            131, 90, 0, 3, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0,
            0, 1, 0, 0, 0, 2, 255, 255, 255, 255,
          ],
        );
      });

      it("of the client node", () => {
        assertEncoded(
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            [3, 2, 1],
          ),
          [
            131,
            90,
            ...[0, 3],
            ...clientNodeBytes,
            ...clientCreationBytes,
            ...[0, 0, 0, 3, 0, 0, 0, 2, 0, 0, 0, 1],
          ],
        );
      });

      it("1 id word", () => {
        assertEncoded(
          Type.reference("a@host", 1, [7]),
          [
            131, 90, 0, 1, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0,
            0, 7,
          ],
        );
      });

      it("5 id words", () => {
        assertEncoded(
          Type.reference("a@host", 1, [1, 2, 3, 4, 5]),
          [
            131, 90, 0, 5, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0,
            0, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0, 5,
          ],
        );
      });
    });

    describe("function captures", () => {
      const buildCapture = (module, name, arity) =>
        Type.functionCapture(module, name, arity, [], contextFixture());

      it("Elixir function", () => {
        assertEncoded(
          buildCapture("Enum", "map", 2),
          [
            131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117,
            109, 119, 3, 109, 97, 112, 97, 2,
          ],
        );
      });

      it("Erlang function", () => {
        assertEncoded(
          buildCapture(":lists", "map", 2),
          [
            131, 113, 119, 5, 108, 105, 115, 116, 115, 119, 3, 109, 97, 112, 97,
            2,
          ],
        );
      });

      it("arity 255", () => {
        assertEncoded(
          buildCapture(":m", "f", 255),
          [131, 113, 119, 1, 109, 119, 1, 102, 97, 255],
        );
      });
    });

    // The layout is the BEAM's. The uniq bytes and the node of the PID are the client's own.
    describe("local funs", () => {
      const initPidBytes = [
        88,
        ...clientNodeBytes,
        ...new Array(8).fill(0),
        ...clientCreationBytes,
      ];

      // Funs of the Erlang module u.
      const buildCompiledFun = (arity, index, env) =>
        Type.compiledFunction(
          Type.atom("u"),
          "-a/2-fun-0-",
          arity,
          index,
          33408613,
          env,
          (...args) => Type.tuple(args),
        );

      const compiledFunWithoutEnvBytes = [
        112,
        ...[0, 0, 0, 69], // size
        0, // arity
        ...[0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 253, 198, 101], // new uniq
        ...[0, 0, 0, 1], // new index
        ...[0, 0, 0, 0], // env size
        ...[119, 1, 117], // module
        ...[97, 1], // index
        ...[98, 1, 253, 198, 101], // uniq
        ...initPidBytes,
      ];

      beforeEach(() => {
        ERTS.funSequence.reset();
      });

      it("compiled, without env", () => {
        assertEncoded(buildCompiledFun(0, 1, []), [
          131,
          ...compiledFunWithoutEnvBytes,
        ]);
      });

      it("compiled, with env", () => {
        const env = [integer1, atomB];

        assertEncoded(buildCompiledFun(1, 0, env), [
          131,
          112,
          ...[0, 0, 0, 74],
          1,
          ...[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 253, 198, 101],
          ...[0, 0, 0, 0],
          ...[0, 0, 0, 2],
          ...[119, 1, 117],
          ...[97, 0],
          ...[98, 1, 253, 198, 101],
          ...initPidBytes,
          ...[97, 1],
          ...[119, 1, 98],
        ]);

        assert.deepStrictEqual(env, [integer1, atomB]);
      });

      it("in the env of another fun, with terms after it", () => {
        const fun = buildCompiledFun(1, 2, [
          buildCompiledFun(0, 1, []),
          integer5,
        ]);

        assertEncoded(Type.tuple([fun, integer6]), [
          131,
          ...[104, 2],
          112,
          ...[0, 0, 0, 141],
          1,
          ...[0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 1, 253, 198, 101],
          ...[0, 0, 0, 2],
          ...[0, 0, 0, 2],
          ...[119, 1, 117],
          ...[97, 2],
          ...[98, 1, 253, 198, 101],
          ...initPidBytes,
          ...compiledFunWithoutEnvBytes,
          ...[97, 5],
          ...[97, 6],
        ]);
      });

      it("interpreted, without env", () => {
        const fun = Type.anonymousFunction(
          2,
          [],
          contextFixture({module: "M"}),
        );

        assertEncoded(fun, [
          131,
          112,
          ...[0, 0, 0, 73],
          2,
          ...[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
          ...[0, 0, 0, 1],
          ...[0, 0, 0, 0],
          ...[119, 8, 69, 108, 105, 120, 105, 114, 46, 77],
          ...[97, 1],
          ...[97, 1],
          ...initPidBytes,
        ]);
      });

      it("interpreted, with env", () => {
        const fun = Type.anonymousFunction(
          0,
          [],
          contextFixture({module: "M", vars: {x: integer1, y: atomB}}),
        );

        assertEncoded(fun, [
          131,
          112,
          ...[0, 0, 0, 78],
          0,
          ...[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
          ...[0, 0, 0, 1],
          ...[0, 0, 0, 2],
          ...[119, 8, 69, 108, 105, 120, 105, 114, 46, 77],
          ...[97, 1],
          ...[97, 1],
          ...initPidBytes,
          ...[97, 1],
          ...[119, 1, 98],
        ]);
      });

      it("interpreted, with a number over 31 bits", () => {
        ERTS.funSequence.advanceTo(2 ** 31);

        const fun = Type.anonymousFunction(
          0,
          [],
          contextFixture({module: "M"}),
        );

        assertEncoded(fun, [
          131,
          112,
          ...[0, 0, 0, 79],
          0,
          ...[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 128, 0, 0, 1],
          ...[128, 0, 0, 1],
          ...[0, 0, 0, 0],
          ...[119, 8, 69, 108, 105, 120, 105, 114, 46, 77],
          ...[98, 128, 0, 0, 1],
          ...[98, 128, 0, 0, 1],
          ...initPidBytes,
        ]);
      });

      it("interpreted, defined outside of any module", () => {
        const fun = Type.anonymousFunction(0, [], Interpreter.buildContext());

        assertEncoded(fun, [
          131,
          112,
          ...[0, 0, 0, 68],
          0,
          ...[0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1],
          ...[0, 0, 0, 1],
          ...[0, 0, 0, 0],
          ...[119, 3, 110, 105, 108],
          ...[97, 1],
          ...[97, 1],
          ...initPidBytes,
        ]);
      });
    });

    describe("native records", () => {
      it("exported, fields in declaration order", () => {
        const record = nativeRecordFixture([integer1, Type.tuple([integer2])], {
          module: "my_mod",
          name: "my_rec",
          isExported: true,
          fieldNames: ["y", "x"],
        });

        assertEncoded(
          record,
          [
            131, 67, 0, 0, 0, 2, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
            109, 121, 95, 114, 101, 99, 119, 1, 121, 119, 1, 120, 97, 1, 104, 1,
            97, 2,
          ],
        );
      });

      it("non-exported, without fields", () => {
        const record = nativeRecordFixture([], {
          module: "my_mod",
          name: "my_rec",
          isExported: false,
          fieldNames: [],
        });

        assertEncoded(
          record,
          [
            131, 67, 0, 0, 0, 0, 0, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
            109, 121, 95, 114, 101, 99,
          ],
        );
      });
    });

    describe("minor version", () => {
      const textBytes = (text) => [...Buffer.from(text, "latin1")];

      const captureBytes = [
        131,
        113,
        ...[100, 0, 11, ...textBytes("Elixir.Enum")],
        ...[100, 0, 3, ...textBytes("map")],
        ...[97, 2],
      ];

      const assertEncodedFloat = (value, text) => {
        const padding = new Array(31 - text.length).fill(0);

        assertEncoded(
          Type.float(value),
          [131, 99, ...textBytes(text), ...padding],
          {minorVersion: 0},
        );
      };

      describe("0, floats", () => {
        it("positive", () => {
          assertEncodedFloat(1.5, "1.50000000000000000000e+00");
        });

        it("0.0", () => {
          assertEncodedFloat(0.0, "0.00000000000000000000e+00");
        });

        it("-0.0", () => {
          assertEncodedFloat(-0.0, "-0.00000000000000000000e+00");
        });

        it("tie, rounded to even", () => {
          assertEncodedFloat(
            100000000000.0009765625,
            "1.00000000000000976562e+11",
          );
        });

        it("the longest text", () => {
          assertEncodedFloat(-Number.MAX_VALUE, "-1.79769313486231570815e+308");
        });

        it("the smallest positive one", () => {
          assertEncodedFloat(Number.MIN_VALUE, "4.94065645841246544177e-324");
        });
      });

      it("1, float", () => {
        assertEncoded(Type.float(1.5), [131, 70, 63, 248, 0, 0, 0, 0, 0, 0], {
          minorVersion: 1,
        });
      });

      [0, 1].forEach((minorVersion) => {
        describe(`${minorVersion}, atoms`, () => {
          const opts = {minorVersion};

          it("ASCII name", () => {
            assertEncoded(atomAbc, [131, 100, 0, 3, 97, 98, 99], opts);
          });

          it("empty name", () => {
            assertEncoded(Type.atom(""), [131, 100, 0, 0], opts);
          });

          it("name with the last Latin-1 character", () => {
            assertEncoded(Type.atom("éÿ"), [131, 100, 0, 2, 233, 255], opts);
          });

          it("name with the first character outside Latin-1", () => {
            assertEncoded(
              Type.atom("éĀ"),
              [131, 119, 4, 195, 169, 196, 128],
              opts,
            );
          });

          it("name with a character outside the BMP", () => {
            assertEncoded(
              Type.atom("😀"),
              [131, 119, 4, 240, 159, 152, 128],
              opts,
            );
          });

          it("Latin-1 name over 255 bytes in UTF-8", () => {
            assertEncoded(
              Type.atom("é".repeat(200)),
              [131, 100, 0, 200, ...new Array(200).fill(233)],
              opts,
            );
          });

          it("other name over 255 bytes", () => {
            assertEncoded(
              Type.atom("ż".repeat(128)),
              [131, 118, 1, 0, ...new Array(128).fill([197, 188]).flat()],
              opts,
            );
          });

          it("the same atoms twice", () => {
            assertEncoded(
              Type.tuple([atomA, Type.atom("ż"), atomA, Type.atom("ż")]),
              [
                131, 104, 4, 100, 0, 1, 97, 119, 2, 197, 188, 100, 0, 1, 97,
                119, 2, 197, 188,
              ],
              opts,
            );
          });

          it("inside a function capture", () => {
            assertEncoded(
              Interpreter.buildFunctionCapture(
                Type.alias("Enum"),
                Type.atom("map"),
                integer2,
              ),
              captureBytes,
              opts,
            );
          });

          it("inside a PID", () => {
            assertEncoded(
              Type.pid("a@host", [1, 2, 3]),
              [
                131, 88, 100, 0, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0,
                0, 0, 2, 0, 0, 0, 3,
              ],
              opts,
            );
          });
        });
      });

      it("2 is the default", () => {
        const term = Type.tuple([Type.atom("é"), Type.float(1.5)]);

        const expected = [
          131, 104, 2, 119, 2, 195, 169, 70, 63, 248, 0, 0, 0, 0, 0, 0,
        ];

        assertEncoded(term, expected);
        assertEncoded(term, expected, {minorVersion: 2});
      });
    });

    describe("deterministic", () => {
      const opts = {deterministic: true};

      it("empty map", () => {
        assertEncoded(Type.map(), [131, 116, 0, 0, 0, 0], opts);
      });

      it("atom keys, sorted by name", () => {
        // %{b: 1, a: 2, c: 3}
        const term = Type.map([
          [atomB, integer1],
          [atomA, integer2],
          [atomC, integer3],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 3, 119, 1, 97, 97, 2, 119, 1, 98, 97, 1, 119, 1,
            99, 97, 3,
          ],
          opts,
        );
      });

      it("keys of many types", () => {
        // %{"s" => 1, [1] => 2, %{} => 3, {1} => 4, :a => 5, 2 => 6, [] => 7}
        const term = Type.map([
          [Type.bitstring("s"), integer1],
          [Type.list([integer1]), integer2],
          [Type.map(), integer3],
          [Type.tuple([integer1]), integer4],
          [atomA, Type.integer(5)],
          [integer2, Type.integer(6)],
          [Type.list(), Type.integer(7)],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 7, 97, 2, 97, 6, 119, 1, 97, 97, 5, 104, 1, 97,
            1, 97, 4, 116, 0, 0, 0, 0, 97, 3, 106, 97, 7, 107, 0, 1, 1, 97, 2,
            109, 0, 0, 0, 1, 115, 97, 1,
          ],
          opts,
        );
      });

      it("1 and 1.0 as keys", () => {
        // %{1.0 => :b, 1 => :a}
        const term = Type.map([
          [float1, atomB],
          [integer1, atomA],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 2, 97, 1, 119, 1, 97, 70, 63, 240, 0, 0, 0, 0, 0,
            0, 119, 1, 98,
          ],
          opts,
        );
      });

      it("0.0 and -0.0 as keys", () => {
        // %{0.0 => :b, -0.0 => :a}
        const term = Type.map([
          [Type.float(0.0), atomB],
          [Type.float(-0.0), atomA],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 2, 70, 128, 0, 0, 0, 0, 0, 0, 0, 119, 1, 97, 70,
            0, 0, 0, 0, 0, 0, 0, 0, 119, 1, 98,
          ],
          opts,
        );
      });

      it("nested maps", () => {
        // %{b: %{d: 1, c: 2}, a: [{%{f: 3, e: 4}}]}
        const term = Type.map([
          [
            atomB,
            Type.map([
              [Type.atom("d"), integer1],
              [atomC, integer2],
            ]),
          ],
          [
            atomA,
            Type.list([
              Type.tuple([
                Type.map([
                  [Type.atom("f"), integer3],
                  [Type.atom("e"), integer4],
                ]),
              ]),
            ]),
          ],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 2, 119, 1, 97, 108, 0, 0, 0, 1, 104, 1, 116, 0,
            0, 0, 2, 119, 1, 101, 97, 4, 119, 1, 102, 97, 3, 106, 119, 1, 98,
            116, 0, 0, 0, 2, 119, 1, 99, 97, 2, 119, 1, 100, 97, 1,
          ],
          opts,
        );
      });

      it("maps as keys", () => {
        // %{%{b: 1, a: 2} => %{d: 1, c: 2}, %{b: 1, a: 1} => 0}
        const term = Type.map([
          [
            Type.map([
              [atomB, integer1],
              [atomA, integer2],
            ]),
            Type.map([
              [Type.atom("d"), integer1],
              [atomC, integer2],
            ]),
          ],
          [
            Type.map([
              [atomB, integer1],
              [atomA, integer1],
            ]),
            Type.integer(0),
          ],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 2, 116, 0, 0, 0, 2, 119, 1, 97, 97, 1, 119, 1,
            98, 97, 1, 97, 0, 116, 0, 0, 0, 2, 119, 1, 97, 97, 2, 119, 1, 98,
            97, 1, 116, 0, 0, 0, 2, 119, 1, 99, 97, 2, 119, 1, 100, 97, 1,
          ],
          opts,
        );
      });

      it("over 32 keys", () => {
        // Map.new(40..1//-1, &{&1, &1 + 100})
        const term = Type.map(
          Array.from({length: 40}, (_, i) => [
            Type.integer(40 - i),
            Type.integer(140 - i),
          ]),
        );

        const pairBytes = Array.from({length: 40}, (_, i) => [
          97,
          i + 1,
          97,
          i + 101,
        ]).flat();

        assertEncoded(term, [131, 116, 0, 0, 0, 40, ...pairBytes], opts);
      });

      it("leaves the map itself unchanged", () => {
        const term = Type.map([
          [atomB, integer1],
          [atomA, integer2],
        ]);

        const keys = [...Type.mapKeys(term)];
        encode(term, opts);

        assert.deepStrictEqual(Type.mapKeys(term), keys);
      });

      it("with minor version 0", () => {
        // %{b: 1.5, a: :é}
        const term = Type.map([
          [atomB, Type.float(1.5)],
          [atomA, Type.atom("é")],
        ]);

        assertEncoded(
          term,
          [
            131, 116, 0, 0, 0, 2, 100, 0, 1, 97, 100, 0, 1, 233, 100, 0, 1, 98,
            99, 49, 46, 53, 48, 48, 48, 48, 48, 48, 48, 48, 48, 48, 48, 48, 48,
            48, 48, 48, 48, 48, 48, 101, 43, 48, 48, 0, 0, 0, 0, 0,
          ],
          {deterministic: true, minorVersion: 0},
        );
      });
    });

    describe("local", () => {
      const assertEncodedLocal = (term, expectedTermBytes) => {
        const hash = Erlang["_local_term_hash/1"](
          Uint8Array.from(expectedTermBytes),
        );

        const hashBytes = [24, 16, 8, 0].map((shift) => (hash >>> shift) & 255);

        assertEncoded(term, [131, 121, ...hashBytes, ...expectedTermBytes], {
          local: true,
        });
      };

      it("own PID", () => {
        const term = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          1,
          2,
          ERTS.nodeTable.clientCreation,
        ]);

        assertEncodedLocal(term, [
          88,
          106,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          2,
          ...clientCreationBytes,
        ]);
      });

      it("own port", () => {
        const term = Type.port(ERTS.nodeTable.CLIENT_NODE, [
          5,
          ERTS.nodeTable.clientCreation,
        ]);

        assertEncodedLocal(term, [
          120,
          106,
          0,
          0,
          0,
          0,
          0,
          0,
          0,
          5,
          ...clientCreationBytes,
        ]);
      });

      it("own reference", () => {
        const term = Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation,
          [1, 2],
        );

        assertEncodedLocal(term, [
          90,
          0,
          2,
          106,
          ...clientCreationBytes,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          2,
        ]);
      });

      it("identifiers of another node", () => {
        const term = Type.tuple([
          Type.pid("n", [1, 2, 3]),
          Type.port("n", [5, 3]),
          Type.reference("n", 3, [1]),
        ]);

        assertEncodedLocal(term, [
          ...[104, 3],
          ...[88, 119, 1, 110, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3],
          ...[120, 119, 1, 110, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 3],
          ...[90, 0, 1, 119, 1, 110, 0, 0, 0, 3, 0, 0, 0, 1],
        ]);
      });

      it("identifier of the client node with another creation", () => {
        const term = Type.pid(ERTS.nodeTable.CLIENT_NODE, [1, 2, 3]);

        assertEncodedLocal(term, [
          88,
          ...clientNodeBytes,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          2,
          0,
          0,
          0,
          3,
        ]);
      });

      it("atom with the name of the client node", () => {
        assertEncodedLocal(
          Type.atom(ERTS.nodeTable.CLIENT_NODE),
          clientNodeBytes,
        );
      });

      it("term longer than the initial buffer", () => {
        const term = Type.bitstring("a".repeat(1000));

        assertEncodedLocal(term, [
          109,
          0,
          0,
          3,
          232,
          ...new Array(1000).fill(97),
        ]);
      });

      it("local fun, whose creator is an own PID", () => {
        const fun = Type.compiledFunction(
          Type.atom("u"),
          "-a/2-fun-0-",
          0,
          1,
          33408613,
          [],
          () => integer1,
        );

        const bytes = encode(fun, {local: true});
        const creatorBytes = bytes.slice(-14);

        assert.deepStrictEqual(
          creatorBytes,
          Uint8Array.from([
            88,
            106,
            ...new Array(8).fill(0),
            ...clientCreationBytes,
          ]),
        );

        // The size covers everything after the tag.
        assert.deepStrictEqual(
          bytes.slice(6, 11),
          Uint8Array.from([112, 0, 0, 0, bytes.length - 7]),
        );
      });

      it("with minor version 1", () => {
        const bytes = encode(atomX, {local: true, minorVersion: 1});

        assert.deepStrictEqual(
          bytes.slice(6),
          Uint8Array.from([100, 0, 1, 120]),
        );
      });
    });

    it("raises for a value that isn't a term, like a client query", () => {
      assert.throw(
        () => encode(Type.list([{entity: "MyEntity"}])),
        HologramInterpreterError,
        'encoding {"entity":"MyEntity"} in the external term format is not yet implemented in Hologram',
      );
    });

    it("terms that hold terms of other types", () => {
      // {[{[], [[1, :a]]}], "x", [%{1 => {2}}]}
      const term = Type.tuple([
        Type.list([
          Type.tuple([Type.list(), Type.list([Type.list([integer1, atomA])])]),
        ]),
        Type.bitstring("x"),
        Type.list([Type.map([[integer1, Type.tuple([integer2])]])]),
      ]);

      assertEncoded(
        term,
        [
          131, 104, 3, 108, 0, 0, 0, 1, 104, 2, 106, 108, 0, 0, 0, 1, 108, 0, 0,
          0, 2, 97, 1, 119, 1, 97, 106, 106, 106, 109, 0, 0, 0, 1, 120, 108, 0,
          0, 0, 1, 116, 0, 0, 0, 1, 97, 1, 104, 1, 97, 2, 106,
        ],
      );
    });
  });

  describe("_local_term_hash/1", () => {
    const localTermHash = Erlang["_local_term_hash/1"];
    const seed = ERTS.localTermHashSeed;

    afterEach(() => {
      ERTS.localTermHashSeed = seed;
    });

    it("is the 32-bit FNV-1a hash of the seed and the bytes", () => {
      // The published FNV-1a hash of "foobar"
      ERTS.localTermHashSeed = 0x666f6f62;

      assert.strictEqual(localTermHash(Uint8Array.from([97, 114])), 0xbf9cf968);
    });

    it("no bytes", () => {
      ERTS.localTermHashSeed = 0;

      assert.strictEqual(localTermHash(new Uint8Array()), 0x4b95f515);
    });

    it("depends on the seed", () => {
      const bytes = Uint8Array.from([97, 1]);

      ERTS.localTermHashSeed = 1;
      const hash1 = localTermHash(bytes);

      ERTS.localTermHashSeed = 2;
      const hash2 = localTermHash(bytes);

      assert.notStrictEqual(hash1, hash2);
    });
  });

  describe("_next_heap_size/1", () => {
    const nextHeapSize = Erlang["_next_heap_size/1"];

    it("rounds up to a heap size", () => {
      const expected = [
        [0, 12],
        [12, 12],
        [13, 38],
        [39, 51],
        [233, 233],
        [234, 376],
        [1000, 1598],
        [1599, 2586],
        [46422, 46422],
        [100000, 121536],
        [833026, 833026],
        [833027, 999631],
        [1000000, 1199557],
        [5000000, 5157867],
      ];

      for (const [size, heapSize] of expected) {
        assert.strictEqual(nextHeapSize(size), heapSize);
      }
    });

    it("gives null past the largest heap size", () => {
      assert.strictEqual(nextHeapSize(885767171276247), 885767171276247);
      assert.isNull(nextHeapSize(885767171276248));
    });
  });

  describe("_parse_datetime/2", () => {
    const parseDatetime = Erlang["_parse_datetime/2"];

    const datetime = (year, month, day, hour, minute, second) =>
      Type.tuple([
        Type.tuple([
          Type.integer(year),
          Type.integer(month),
          Type.integer(day),
        ]),
        Type.tuple([
          Type.integer(hour),
          Type.integer(minute),
          Type.integer(second),
        ]),
      ]);

    it("returns the parts of a valid datetime as BigInts", () => {
      assert.deepStrictEqual(
        parseDatetime(datetime(2023, 11, 14, 22, 13, 20), 1600),
        [2023n, 11n, 14n, 22n, 13n, 20n],
      );
    });

    it("accepts bigint elements", () => {
      const term = Type.tuple([
        Type.tuple([Type.integer(2023n), Type.integer(11n), Type.integer(14n)]),
        Type.tuple([Type.integer(22n), Type.integer(13n), Type.integer(20n)]),
      ]);

      assert.deepStrictEqual(parseDatetime(term, 1600), [
        2023n,
        11n,
        14n,
        22n,
        13n,
        20n,
      ]);
    });

    it("accepts the lowest and highest datetime", () => {
      assert.deepStrictEqual(
        parseDatetime(datetime(1600, 1, 1, 0, 0, 0), 1600),
        [1600n, 1n, 1n, 0n, 0n, 0n],
      );

      assert.deepStrictEqual(
        parseDatetime(datetime(2147483646, 12, 31, 23, 59, 59), 1600),
        [2147483646n, 12n, 31n, 23n, 59n, 59n],
      );
    });

    it("rejects a year below the given minimum", () => {
      assert.isNull(parseDatetime(datetime(1599, 12, 31, 23, 59, 59), 1600));
      assert.isNull(parseDatetime(datetime(1901, 12, 31, 23, 59, 59), 1902));
    });

    it("accepts the given minimum year", () => {
      assert.isNotNull(parseDatetime(datetime(1902, 1, 1, 0, 0, 0), 1902));
    });

    it("rejects a year above 2147483646", () => {
      assert.isNull(parseDatetime(datetime(2147483647, 1, 1, 0, 0, 0), 1600));
    });

    it("rejects a month out of range", () => {
      assert.isNull(parseDatetime(datetime(2023, 0, 1, 0, 0, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 13, 1, 0, 0, 0), 1600));
    });

    it("rejects a day out of range", () => {
      assert.isNull(parseDatetime(datetime(2023, 1, 0, 0, 0, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 1, 32, 0, 0, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 4, 31, 0, 0, 0), 1600));
    });

    it("accepts the last day of each month", () => {
      const lastDays = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];

      lastDays.forEach((day, index) => {
        assert.isNotNull(
          parseDatetime(datetime(2023, index + 1, day, 0, 0, 0), 1600),
        );
      });
    });

    it("accepts Feb 29 in leap years", () => {
      assert.isNotNull(parseDatetime(datetime(2000, 2, 29, 0, 0, 0), 1600));
      assert.isNotNull(parseDatetime(datetime(2024, 2, 29, 0, 0, 0), 1600));
    });

    it("rejects Feb 29 in common years", () => {
      assert.isNull(parseDatetime(datetime(1900, 2, 29, 0, 0, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 2, 29, 0, 0, 0), 1600));
    });

    it("rejects an hour out of range", () => {
      assert.isNull(parseDatetime(datetime(2023, 1, 1, -1, 0, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 1, 1, 24, 0, 0), 1600));
    });

    it("rejects a minute out of range", () => {
      assert.isNull(parseDatetime(datetime(2023, 1, 1, 0, -1, 0), 1600));
      assert.isNull(parseDatetime(datetime(2023, 1, 1, 0, 60, 0), 1600));
    });

    it("rejects a second out of range", () => {
      assert.isNull(parseDatetime(datetime(2023, 1, 1, 0, 0, -1), 1600));
      assert.isNull(parseDatetime(datetime(2023, 1, 1, 0, 0, 60), 1600));
    });

    it("rejects a term that is not a tuple", () => {
      assert.isNull(parseDatetime(atomA, 1600));
    });

    it("rejects a tuple of the wrong size", () => {
      const date = Type.tuple([integer1, integer1, integer1]);

      assert.isNull(parseDatetime(Type.tuple([date]), 1600));
      assert.isNull(parseDatetime(Type.tuple([date, date, date]), 1600));
    });

    it("rejects a date or time that is not a 3-tuple", () => {
      const triple = Type.tuple([integer1, integer1, integer1]);
      const pair = Type.tuple([integer1, integer1]);

      assert.isNull(parseDatetime(Type.tuple([pair, triple]), 1600));
      assert.isNull(parseDatetime(Type.tuple([triple, pair]), 1600));
      assert.isNull(parseDatetime(Type.tuple([atomA, triple]), 1600));
      assert.isNull(parseDatetime(Type.tuple([triple, atomA]), 1600));
    });

    it("rejects a non-integer element", () => {
      const term = Type.tuple([
        Type.tuple([Type.integer(2023), integer1, integer1]),
        Type.tuple([integer0, integer0, float1]),
      ]);

      assert.isNull(parseDatetime(term, 1600));
    });
  });

  describe("*/2", () => {
    const testedFun = Erlang["*/2"];

    it("float * float", () => {
      assert.deepStrictEqual(testedFun(float2, float3), float6);
    });

    it("float * integer", () => {
      assert.deepStrictEqual(testedFun(float3, integer2), float6);
    });

    it("integer * float", () => {
      assert.deepStrictEqual(testedFun(integer2, float3), float6);
    });

    it("integer * integer", () => {
      assert.deepStrictEqual(testedFun(integer2, integer3), integer6);
    });

    it("integer * integer crossing 2^53", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(94906267), Type.integer(94906267)),
        Type.integer(94906267n * 94906267n),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(n, Type.float(1.0)),
        Type.float(1.3292279957849162e36),
      );
    });

    // Divided back, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const left = Type.integer(2n ** 4_194_175n - 1n);
      const right = Type.integer(2n ** 64n + 1n);

      const result = testedFun(left, right);

      assert.deepStrictEqual(Erlang["div/2"](result, left), right);
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const half = Type.integer(2n ** 2_097_120n);

      assertBoxedError(
        () => testedFun(half, half),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    // The steps of Integer.pow(3, 3_000_000)
    it("raises SystemLimitError if repeated squaring gets past the integer size limit", () => {
      const pow = (base, exponent) => {
        if (exponent === 1) {
          return base;
        }

        const rest = pow(testedFun(base, base), Math.floor(exponent / 2));

        return exponent % 2 === 0 ? rest : testedFun(base, rest);
      };

      assertBoxedError(
        () => pow(Type.integer(3), 3_000_000),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(atomA, integer1),
        "ArithmeticError",
        "bad argument in arithmetic expression: :a * 1",
      );
    });

    it("raises ArithmeticError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(integer1, atomA),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1 * :a",
      );
    });

    it("raises ArithmeticError if the float result overflows", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0e308), Type.float(10.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1.0e308 * 10.0",
      );
    });

    it("raises ArithmeticError if the integer operand is too big for a float", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(big, Type.float(1.0)),
        "ArithmeticError",
        `bad argument in arithmetic expression: ${Type.integerToBigInt(big)} * 1.0`,
      );
    });

    it("raises ArithmeticError if the integer operand is too big for a float and the other is 0.0", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(big, Type.float(0.0)),
        "ArithmeticError",
        `bad argument in arithmetic expression: ${Type.integerToBigInt(big)} * 0.0`,
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomA, integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("*", Type.list([atomA, integer1])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const half = Type.integer(2n ** 2_097_120n);

      let caught;

      try {
        testedFun(half, half);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;
      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame("*", null);

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(
        Interpreter.isStrictlyEqual(arityOrArgs, Type.list([half, half])),
      );
    });
  });

  describe("+/1", () => {
    const testedFun = Erlang["+/1"];

    it("positive float", () => {
      assert.deepStrictEqual(testedFun(Type.float(1.23)), Type.float(1.23));
    });

    it("positive integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(123)), Type.integer(123));
    });

    it("negative float", () => {
      assert.deepStrictEqual(testedFun(Type.float(-1.23)), Type.float(-1.23));
    });

    it("negative integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(-123)), Type.integer(-123));
    });

    it("0.0 (float)", () => {
      assert.deepStrictEqual(testedFun(Type.float(0.0)), Type.float(0.0));
    });

    it("0 (integer)", () => {
      assert.deepStrictEqual(testedFun(Type.integer(0)), Type.integer(0));
    });

    it("non-number", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArithmeticError",
        "bad argument in arithmetic expression: +(:abc)",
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
        ertsErrorFrame("+", Type.list([atomAbc])),
      ]);
    });
  });

  describe("+/2", () => {
    const testedFun = Erlang["+/2"];

    it("float + float", () => {
      assert.deepStrictEqual(testedFun(float1, float2), float3);
    });

    it("float + integer", () => {
      assert.deepStrictEqual(testedFun(float1, integer2), float3);
    });

    it("integer + float", () => {
      assert.deepStrictEqual(testedFun(integer1, float2), float3);
    });

    it("integer + integer", () => {
      assert.deepStrictEqual(testedFun(integer1, integer2), integer3);
    });

    it("integer + integer crossing 2^53", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(2 ** 53 - 1), integer1),
        Type.integer(2n ** 53n),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does (integer on the left)", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(n, Type.float(0.0)),
        Type.float(1.3292279957849162e36),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does (integer on the right)", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(Type.float(0.0), n),
        Type.float(1.3292279957849162e36),
      );
    });

    // Subtracted back, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const integer = Type.integer(2n ** 4_194_240n - 2n);

      const result = testedFun(integer, integer1);

      assert.deepStrictEqual(Erlang["-/2"](result, integer), integer1);
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      assertBoxedError(
        () => testedFun(max, integer1),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(atomA, integer1),
        "ArithmeticError",
        "bad argument in arithmetic expression: :a + 1",
      );
    });

    it("raises ArithmeticError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(integer1, atomA),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1 + :a",
      );
    });

    it("raises ArithmeticError if the float result overflows", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0e308), Type.float(1.0e308)),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1.0e308 + 1.0e308",
      );
    });

    it("raises ArithmeticError if the integer operand is too big for a float", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(big, Type.float(0.0)),
        "ArithmeticError",
        `bad argument in arithmetic expression: ${Type.integerToBigInt(big)} + 0.0`,
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomA, integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("+", Type.list([atomA, integer1])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      let caught;

      try {
        testedFun(max, integer1);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;
      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame("+", null);

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(
        Interpreter.isStrictlyEqual(arityOrArgs, Type.list([max, integer1])),
      );
    });
  });

  describe("++/2", () => {
    const testedFun = Erlang["++/2"];

    it("concatenates a proper non-empty list and another proper non-empty list", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.list([Type.integer(3), Type.integer(4)]);

      const result = testedFun(left, right);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("concatenates a proper non-empty list and an improper list", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.improperList([Type.integer(3), Type.integer(4)]);

      const result = testedFun(left, right);

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("concatenates a proper non-empty list and a term that is not a list", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.integer(3);

      const result = testedFun(left, right);

      const expected = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("first list is empty", () => {
      const left = Type.list();
      const right = Type.list([Type.integer(1), Type.integer(2)]);

      const result = testedFun(left, right);
      const expected = Type.list([Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(result, expected);
    });

    it("first list is empty and the second argument is an improper list", () => {
      const left = Type.list();
      const right = Type.improperList([Type.integer(2), Type.integer(3)]);

      const result = testedFun(left, right);
      const expected = Type.improperList([Type.integer(2), Type.integer(3)]);

      assert.deepStrictEqual(result, expected);
    });

    it("first list is empty and the second argument is not a list", () => {
      const left = Type.list();
      const right = Type.integer(3);

      const result = testedFun(left, right);

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("second list is empty", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.list();

      const result = testedFun(left, right);
      const expected = Type.list([Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(result, expected);
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares a proper right list as the tail of the result", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.list([Type.integer(3), Type.integer(4)]);

      const result = testedFun(left, right);

      assert.strictEqual(Type.listDrop(result, 2), right);
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares an improper right list as the tail of the result", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.improperList([Type.integer(3), Type.integer(4)]);

      const result = testedFun(left, right);

      assert.strictEqual(Type.listDrop(result, 2), right);
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("returns the left list itself when the right list is empty", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);

      assert.strictEqual(testedFun(left, Type.list()), left);
    });

    it("raises ArgumentError if the first argument is not a list", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the first argument is an improper list", () => {
      assertBoxedError(
        () =>
          testedFun(
            Type.improperList([Type.integer(1), Type.integer(2)]),
            Type.list(),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["++/2"](Type.atom("abc"), Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("++", Type.list([Type.atom("abc"), Type.list()])),
      ]);
    });
  });

  describe("-/1", () => {
    const testedFun = Erlang["-/1"];

    it("positive float", () => {
      assert.deepStrictEqual(testedFun(Type.float(1.23)), Type.float(-1.23));
    });

    it("positive integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(123)), Type.integer(-123));
    });

    it("negative float", () => {
      assert.deepStrictEqual(testedFun(Type.float(-1.23)), Type.float(1.23));
    });

    it("negative integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(-123)), Type.integer(123));
    });

    it("integer at -2^53", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-(2n ** 53n))),
        Type.integer(2n ** 53n),
      );
    });

    it("0.0 (float)", () => {
      assert.deepStrictEqual(testedFun(Type.float(0.0)), Type.float(-0.0));
    });

    it("-0.0 (float)", () => {
      assert.deepStrictEqual(testedFun(Type.float(-0.0)), Type.float(0.0));
    });

    it("0 (integer)", () => {
      assert.deepStrictEqual(testedFun(Type.integer(0)), Type.integer(0));
    });

    it("non-number", () => {
      assertBoxedError(
        () => testedFun(atomAbc),
        "ArithmeticError",
        "bad argument in arithmetic expression: -(:abc)",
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
        ertsErrorFrame("-", Type.list([atomAbc])),
      ]);
    });
  });

  describe("-/2", () => {
    const testedFun = Erlang["-/2"];

    it("float - float", () => {
      assert.deepStrictEqual(testedFun(float3, float2), float1);
    });

    it("float - integer", () => {
      assert.deepStrictEqual(testedFun(float3, integer2), float1);
    });

    it("integer - float", () => {
      assert.deepStrictEqual(testedFun(integer3, float2), float1);
    });

    it("integer - integer", () => {
      assert.deepStrictEqual(testedFun(integer3, integer2), integer1);
    });

    it("integer - integer crossing -2^53", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-(2 ** 53 - 1)), integer1),
        Type.integer(-(2n ** 53n)),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(n, Type.float(0.0)),
        Type.float(1.3292279957849162e36),
      );
    });

    // Subtracted from the operand, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const integer = Type.integer(2n - 2n ** 4_194_240n);

      const result = testedFun(integer, integer1);

      assert.deepStrictEqual(testedFun(integer, result), integer1);
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const min = Type.integer(1n - 2n ** 4_194_240n);

      assertBoxedError(
        () => testedFun(min, integer1),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(atomA, integer1),
        "ArithmeticError",
        "bad argument in arithmetic expression: :a - 1",
      );
    });

    it("raises ArithmeticError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(integer1, atomA),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1 - :a",
      );
    });

    it("raises ArithmeticError if the float result overflows", () => {
      assertBoxedError(
        () => testedFun(Type.float(-1.0e308), Type.float(1.0e308)),
        "ArithmeticError",
        "bad argument in arithmetic expression: -1.0e308 - 1.0e308",
      );
    });

    it("raises ArithmeticError if the integer operand is too big for a float", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(Type.float(1.0), big),
        "ArithmeticError",
        `bad argument in arithmetic expression: 1.0 - ${Type.integerToBigInt(big)}`,
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomA, integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("-", Type.list([atomA, integer1])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const min = Type.integer(1n - 2n ** 4_194_240n);

      let caught;

      try {
        testedFun(min, integer1);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;
      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame("-", null);

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(
        Interpreter.isStrictlyEqual(arityOrArgs, Type.list([min, integer1])),
      );
    });
  });

  describe("--/2", () => {
    const testedFun = Erlang["--/2"];

    it("there are no matching elems", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.list([Type.integer(3), Type.integer(4)]);

      assert.deepStrictEqual(testedFun(left, right), left);
    });

    it("removes the first occurrence of an element in the left list for each element in the right list", () => {
      const left = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(1),
      ]);

      const right = Type.list([
        Type.integer(1),
        Type.integer(3),
        Type.integer(3),
        Type.integer(4),
      ]);

      const expected = Type.list([
        Type.integer(2),
        Type.integer(1),
        Type.integer(2),
        Type.integer(1),
      ]);

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("first list is empty", () => {
      const left = Type.list();
      const right = Type.list([Type.integer(1), Type.integer(2)]);

      assert.deepStrictEqual(testedFun(left, right), left);
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares the rest of the left list after the last removal", () => {
      const left = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
        Type.integer(4),
        Type.integer(5),
      ]);

      const right = Type.list([Type.integer(3), Type.integer(1)]);

      const result = testedFun(left, right);

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(2), Type.integer(4), Type.integer(5)]),
      );

      assert.strictEqual(Type.listDrop(result, 1), Type.listDrop(left, 3));
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares the rest of the left list after the last removal when only the right list is short", () => {
      const left = Type.list(
        Array.from({length: 12}, (_, idx) => Type.integer(idx + 1)),
      );

      const right = Type.list([Type.integer(3), Type.integer(1)]);

      const result = testedFun(left, right);

      assert.deepStrictEqual(
        result,
        Type.list([
          Type.integer(2),
          ...Array.from({length: 9}, (_, idx) => Type.integer(idx + 4)),
        ]),
      );

      assert.strictEqual(Type.listDrop(result, 1), Type.listDrop(left, 3));
    });

    // Client-only, with no Elixir consistency twin - object identity isn't observable on the server.
    it("shares the rest of the left list after the last removal when both lists are long", () => {
      const left = Type.list(
        Array.from({length: 20}, (_, idx) => Type.integer(idx + 1)),
      );

      const right = Type.list(
        [3, 1, 5, 6, 7, 8, 9, 10, 11].map((value) => Type.integer(value)),
      );

      const result = testedFun(left, right);

      assert.deepStrictEqual(
        result,
        Type.list(
          [2, 4, 12, 13, 14, 15, 16, 17, 18, 19, 20].map((value) =>
            Type.integer(value),
          ),
        ),
      );

      assert.strictEqual(Type.listDrop(result, 2), Type.listDrop(left, 11));
    });

    it("long left list, short right list", () => {
      const left = Type.list([
        Type.integer(1),
        Type.float(1.0),
        Type.integer(2),
        Type.integer(1),
        Type.integer(3),
        Type.integer(1),
        Type.integer(2),
        Type.integer(4),
        Type.integer(5),
      ]);

      const right = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(1),
        Type.integer(6),
      ]);

      const expected = Type.list([
        Type.float(1.0),
        Type.integer(3),
        Type.integer(1),
        Type.integer(2),
        Type.integer(4),
        Type.integer(5),
      ]);

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("short left list, long right list", () => {
      const left = Type.list([
        Type.integer(1),
        Type.float(2.0),
        Type.integer(1),
        Type.integer(3),
      ]);

      const right = Type.list([
        Type.integer(3),
        Type.integer(2),
        Type.integer(1),
        ...Array.from({length: 7}, (_, idx) => Type.integer(idx + 4)),
      ]);

      const expected = Type.list([Type.float(2.0), Type.integer(1)]);

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("short left list, long right list removing every left item", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);

      const right = Type.list([
        Type.integer(2),
        Type.integer(1),
        ...Array.from({length: 7}, (_, idx) => Type.integer(idx + 3)),
      ]);

      assert.deepStrictEqual(testedFun(left, right), Type.list());
    });

    it("long lists, removes the first occurrence of an element in the left list for each element in the right list", () => {
      const left = Type.list(
        [1, 2, 3, 1, 2, 3, 1, 2, 3, 4, 5, 6].map((value) =>
          Type.integer(value),
        ),
      );

      const right = Type.list(
        [1, 1, 1, 2, 3, 3, 4, 7, 8, 9].map((value) => Type.integer(value)),
      );

      const expected = Type.list(
        [2, 2, 3, 5, 6].map((value) => Type.integer(value)),
      );

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("long lists, keeps integers and floats apart", () => {
      const left = Type.list([
        Type.integer(1),
        Type.float(1.0),
        Type.integer(2),
        Type.float(2.0),
        Type.atom("a"),
        Type.atom("b"),
        Type.atom("c"),
        Type.atom("d"),
        Type.atom("e"),
      ]);

      const right = Type.list([
        Type.float(1.0),
        Type.integer(2),
        ...Array.from({length: 7}, (_, idx) => Type.integer(idx + 3)),
      ]);

      const expected = Type.list([
        Type.integer(1),
        Type.float(2.0),
        Type.atom("a"),
        Type.atom("b"),
        Type.atom("c"),
        Type.atom("d"),
        Type.atom("e"),
      ]);

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("long lists, compound items", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());
      const fun2 = Type.anonymousFunction(0, [], contextFixture());
      const mapA1 = Type.map([[Type.atom("a"), Type.integer(1)]]);
      const mapA2 = Type.map([[Type.atom("a"), Type.integer(2)]]);
      const nestedList = Type.list([Type.list([Type.integer(1)])]);
      const tuple12 = Type.tuple([Type.integer(1), Type.integer(2)]);
      const tuple12Float = Type.tuple([Type.integer(1), Type.float(2.0)]);
      const list12 = Type.list([Type.integer(1), Type.integer(2)]);

      const left = Type.list([
        mapA1,
        tuple12,
        list12,
        pid1,
        fun1,
        fun2,
        mapA2,
        tuple12Float,
        nestedList,
        Bitstring.fromText("abc"),
        Type.bitstring("abd"),
      ]);

      const right = Type.list([
        tuple12,
        mapA1,
        list12,
        pid1,
        fun1,
        nestedList,
        Bitstring.fromBytes([97, 98, 99]),
        Type.atom("c"),
        Type.atom("d"),
      ]);

      const expected = Type.list([
        fun2,
        mapA2,
        tuple12Float,
        Type.bitstring("abd"),
      ]);

      assert.deepStrictEqual(testedFun(left, right), expected);
    });

    it("second list is empty", () => {
      const left = Type.list([Type.integer(1), Type.integer(2)]);
      const right = Type.list();

      assert.deepStrictEqual(testedFun(left, right), left);
    });

    it("first arg is not a list", () => {
      assertBoxedError(
        () =>
          testedFun(
            Type.atom("abc"),
            Type.list([Type.integer(1), Type.integer(2)]),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("second arg is not a list", () => {
      assertBoxedError(
        () =>
          testedFun(
            Type.list([Type.integer(1), Type.integer(2)]),
            Type.atom("abc"),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    // Removing from a list means walking it to the end, and an improper one has
    // no end to reach.
    it("first arg is an improper list", () => {
      assertBoxedError(
        () =>
          testedFun(
            Type.improperList([Type.integer(1), Type.integer(2)]),
            Type.list([Type.integer(1)]),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("second arg is an improper list", () => {
      assertBoxedError(
        () =>
          testedFun(
            Type.list([Type.integer(1)]),
            Type.improperList([Type.integer(1), Type.integer(2)]),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["--/2"](Type.atom("abc"), Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("--", Type.list([Type.atom("abc"), Type.list()])),
      ]);
    });
  });

  describe("//2", () => {
    const testedFun = Erlang["//2"];

    it("divides float by float", () => {
      assert.deepStrictEqual(
        testedFun(Type.float(3.0), Type.float(2.0)),
        Type.float(1.5),
      );
    });

    it("divides integer by integer", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(3), Type.integer(2)),
        Type.float(1.5),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does (dividend)", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(n, Type.integer(1)),
        Type.float(1.3292279957849162e36),
      );
    });

    it("converts an integer of 2^64 or more the way the BEAM does (divisor)", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(
        testedFun(Type.float(1.0e36), n),
        Type.float(0.7523163845262638),
      );
    });

    it("first arg is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc"), Type.integer(3)),
        "ArithmeticError",
        "bad argument in arithmetic expression: :abc / 3",
      );
    });

    it("second arg is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.integer(3), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression: 3 / :abc",
      );
    });

    it("second arg is equal to (float) 0.0", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.float(0.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1 / 0.0",
      );
    });

    it("second arg is equal to (integer) 0", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.integer(0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1 / 0",
      );
    });

    it("raises ArithmeticError if the float result overflows", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0e308), Type.float(1.0e-10)),
        "ArithmeticError",
        "bad argument in arithmetic expression: 1.0e308 / 1.0e-10",
      );
    });

    it("raises ArithmeticError if the dividend is too big for a float", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(big, Type.integer(1)),
        "ArithmeticError",
        `bad argument in arithmetic expression: ${Type.integerToBigInt(big)} / 1`,
      );
    });

    it("raises ArithmeticError if the divisor is too big for a float", () => {
      const big = Type.integer(1n << 1100n);

      assertBoxedError(
        () => testedFun(Type.integer(1), big),
        "ArithmeticError",
        `bad argument in arithmetic expression: 1 / ${Type.integerToBigInt(big)}`,
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.atom("abc"), Type.integer(3));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("/", Type.list([Type.atom("abc"), Type.integer(3)])),
      ]);
    });
  });

  describe("/=/2", () => {
    const testedFun = Erlang["/=/2"];

    it("atom == atom", () => {
      assertBoxedFalse(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedFalse(testedFun(float1, float1));
    });

    it("float == integer", () => {
      assertBoxedFalse(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedFalse(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedFalse(testedFun(integer1, integer1));
    });

    it("pid == pid", () => {
      assertBoxedFalse(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedTrue(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedTrue(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedTrue(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedTrue(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedTrue(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedTrue(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedTrue(testedFun(integer1, integer2));
    });

    it("pid < pid", () => {
      assertBoxedTrue(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedTrue(testedFun(pid1, tuple2));
    });

    it("tuple < tuple", () => {
      assertBoxedTrue(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedTrue(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedTrue(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedTrue(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedTrue(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedTrue(testedFun(integer2, integer1));
    });

    it("pid > pid", () => {
      assertBoxedTrue(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1B2));
    });

    it("map is a subset of the other map", () => {
      assertBoxedTrue(testedFun(mapA1, mapA1B2));
    });

    it("map is a superset of the other map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1));
    });

    it("maps of the same size with different keys", () => {
      assertBoxedTrue(testedFun(mapA1, mapB1));
    });

    it("empty map == non-empty map", () => {
      assertBoxedTrue(testedFun(Type.map(), mapA1));
    });

    it("list holding an integer == list holding a float of the same value", () => {
      assertBoxedFalse(testedFun(listWithInteger, listWithFloat));
    });

    it("list holding an integer == list holding a float of a different value", () => {
      assertBoxedTrue(testedFun(listWithInteger, listWithDifferentFloat));
    });

    it("nested lists holding an integer and a float of the same value", () => {
      assertBoxedFalse(testedFun(nestedListWithInteger, nestedListWithFloat));
    });

    it("tuple holding an integer == tuple holding a float of the same value", () => {
      assertBoxedFalse(testedFun(tupleWithInteger, tupleWithFloat));
    });

    it("map value that is an integer == map value that is a float of the same value", () => {
      assertBoxedFalse(testedFun(mapA1, mapA1Float));
    });

    it("map keys that are an integer and a float of the same value", () => {
      assertBoxedTrue(testedFun(mapWithIntegerKey, mapWithFloatKey));
    });

    // TODO: reference, function, port, bitstring
  });

  describe("</2", () => {
    const testedFun = Erlang["</2"];

    describe("integers on both sides of 2^53", () => {
      it("MAX_SAFE_INTEGER number vs 2^53 BigInt", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2 ** 53 - 1), Type.integer(2n ** 53n)),
        );
      });

      it("2^53 BigInt vs MAX_SAFE_INTEGER number", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2n ** 53n), Type.integer(2 ** 53 - 1)),
        );
      });

      it("-(2^53) BigInt vs MIN_SAFE_INTEGER number", () => {
        assertBoxedTrue(
          testedFun(
            Type.integer(-(2n ** 53n)),
            Type.integer(Number.MIN_SAFE_INTEGER),
          ),
        );
      });

      it("equal BigInts", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2n ** 60n), Type.integer(2n ** 60n)),
        );
      });
    });

    it("atom == atom", () => {
      assertBoxedFalse(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedFalse(testedFun(float1, float1));
    });

    it("float == integer", () => {
      assertBoxedFalse(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedFalse(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedFalse(testedFun(integer1, integer1));
    });

    it("list == list", () => {
      assertBoxedFalse(testedFun(list1, list1));
    });

    it("pid == pid", () => {
      assertBoxedFalse(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedTrue(testedFun(atomA, atomB));
    });

    it("atom < atom, character above U+FFFF", () => {
      assertBoxedTrue(testedFun(Type.atom("\uFFFD"), Type.atom("😀")));
    });

    it("float < atom (always)", () => {
      assertBoxedTrue(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedTrue(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedTrue(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedTrue(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedTrue(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedTrue(testedFun(integer1, integer2));
    });

    it("list < list", () => {
      assertBoxedTrue(testedFun(list1, list2));
    });

    it("pid < pid", () => {
      assertBoxedTrue(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedTrue(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedTrue(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedFalse(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedFalse(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedFalse(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedFalse(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedFalse(testedFun(integer2, integer1));
    });

    it("list > list", () => {
      assertBoxedFalse(testedFun(list2, list1));
    });

    it("pid > pid", () => {
      assertBoxedFalse(testedFun(pid2, pid1));
    });

    it("pid < pid, only the serial differs", () => {
      const left = Type.pid("a@host", [11, 1, 1]);
      const right = Type.pid("a@host", [11, 2, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, only the id differs", () => {
      const left = Type.pid("a@host", [1, 5, 1]);
      const right = Type.pid("a@host", [2, 5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, only the node differs", () => {
      const left = Type.pid("a@host", [11, 5, 1]);
      const right = Type.pid("b@host", [11, 5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, only the creation differs", () => {
      const left = Type.pid("a@host", [11, 5, 1]);
      const right = Type.pid("a@host", [11, 5, 2]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, the serial decides before the id", () => {
      const left = Type.pid("a@host", [2, 1, 1]);
      const right = Type.pid("a@host", [1, 2, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, the id decides before the node", () => {
      const left = Type.pid("b@host", [1, 5, 1]);
      const right = Type.pid("a@host", [2, 5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, the id decides before the creation", () => {
      const left = Type.pid("a@host", [0, 5, 9]);
      const right = Type.pid("a@host", [1, 5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("pid < pid, the node decides before the creation", () => {
      const left = Type.pid("a@host", [11, 5, 2]);
      const right = Type.pid("b@host", [11, 5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("port < port, only the node differs", () => {
      const left = Type.port("a@host", [5, 1]);
      const right = Type.port("b@host", [5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("port < port, only the creation differs", () => {
      const left = Type.port("a@host", [5, 1]);
      const right = Type.port("a@host", [5, 2]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("port < port, only the id differs", () => {
      const left = Type.port("a@host", [1, 1]);
      const right = Type.port("a@host", [2, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("port < port, the node decides before the creation", () => {
      const left = Type.port("a@host", [5, 2]);
      const right = Type.port("b@host", [5, 1]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("port < port, the creation decides before the id", () => {
      const left = Type.port("a@host", [1, 1]);
      const right = Type.port("a@host", [0, 9]);

      assertBoxedTrue(testedFun(left, right));
      assertBoxedFalse(testedFun(right, left));
    });

    it("tuple > tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1B2));
    });

    it("map < map", () => {
      assertBoxedTrue(testedFun(mapA1, mapB1));
    });

    it("map > map", () => {
      assertBoxedFalse(testedFun(mapB1, mapA1));
    });

    it("integer < map (always)", () => {
      assertBoxedTrue(testedFun(integer1, mapA1));
    });

    it("atom < function (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());

      assertBoxedTrue(testedFun(atomA, fun1));
    });

    it("reference < function (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());
      const reference = Type.reference("my_node@my_host", 1, [3, 2, 1]);

      assertBoxedTrue(testedFun(reference, fun1));
    });

    it("local function < capture (always)", () => {
      const closure = Type.anonymousFunction(0, [], contextFixture());

      const capture = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(closure, capture));
    });

    it("capture < capture", () => {
      const capture1 = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      const capture2 = Type.functionCapture(
        ":lists",
        "sort",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture1, capture2));
    });

    // TODO: port, bitstring
  });

  describe("=/=/2", () => {
    const testedFun = Erlang["=/=/2"];

    it("atom == atom", () => {
      assertBoxedFalse(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedFalse(testedFun(float1, float1));
    });

    it("negative zero float == positive zero float", () => {
      assertBoxedTrue(testedFun(Type.float(-0.0), Type.float(0.0)));
    });

    it("float == integer", () => {
      assertBoxedTrue(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedTrue(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedFalse(testedFun(integer1, integer1));
    });

    it("pid == pid", () => {
      assertBoxedFalse(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedTrue(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedTrue(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedTrue(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedTrue(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedTrue(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedTrue(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedTrue(testedFun(integer1, integer2));
    });

    it("pid < pid", () => {
      assertBoxedTrue(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedTrue(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedTrue(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedTrue(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedTrue(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedTrue(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedTrue(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedTrue(testedFun(integer2, integer1));
    });

    it("pid > pid", () => {
      assertBoxedTrue(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1B2));
    });

    it("map is a subset of the other map", () => {
      assertBoxedTrue(testedFun(mapA1, mapA1B2));
    });

    it("map is a superset of the other map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1));
    });

    it("maps of the same size with different keys", () => {
      assertBoxedTrue(testedFun(mapA1, mapB1));
    });

    it("empty map == non-empty map", () => {
      assertBoxedTrue(testedFun(Type.map(), mapA1));
    });

    // TODO: reference, function, port, list, bitstring
  });

  describe("=:=/2", () => {
    const testedFun = Erlang["=:=/2"];

    it("atom == atom", () => {
      assertBoxedTrue(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedTrue(testedFun(float1, float1));
    });

    it("negative zero float == positive zero float", () => {
      assertBoxedFalse(testedFun(Type.float(-0.0), Type.float(0.0)));
    });

    it("float == integer", () => {
      assertBoxedFalse(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedFalse(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedTrue(testedFun(integer1, integer1));
    });

    it("pid == pid", () => {
      assertBoxedTrue(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedFalse(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedFalse(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedFalse(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedFalse(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedFalse(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedFalse(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedFalse(testedFun(integer1, integer2));
    });

    it("pid < pid", () => {
      assertBoxedFalse(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedFalse(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedFalse(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedFalse(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedFalse(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedFalse(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedFalse(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedFalse(testedFun(integer2, integer1));
    });

    it("pid > pid", () => {
      assertBoxedFalse(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1B2));
    });

    it("map is a subset of the other map", () => {
      assertBoxedFalse(testedFun(mapA1, mapA1B2));
    });

    it("map is a superset of the other map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1));
    });

    it("maps of the same size with different keys", () => {
      assertBoxedFalse(testedFun(mapA1, mapB1));
    });

    it("empty map == non-empty map", () => {
      assertBoxedFalse(testedFun(Type.map(), mapA1));
    });

    // TODO: reference, function, port, list, bitstring
  });

  describe("=</2", () => {
    const testedFun = Erlang["=</2"];

    describe("integers on both sides of 2^53", () => {
      it("MAX_SAFE_INTEGER number vs 2^53 BigInt", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2 ** 53 - 1), Type.integer(2n ** 53n)),
        );
      });

      it("2^53 BigInt vs MAX_SAFE_INTEGER number", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2n ** 53n), Type.integer(2 ** 53 - 1)),
        );
      });

      it("-(2^53) BigInt vs MIN_SAFE_INTEGER number", () => {
        assertBoxedTrue(
          testedFun(
            Type.integer(-(2n ** 53n)),
            Type.integer(Number.MIN_SAFE_INTEGER),
          ),
        );
      });

      it("equal BigInts", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2n ** 60n), Type.integer(2n ** 60n)),
        );
      });
    });

    it("atom == atom", () => {
      assertBoxedTrue(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedTrue(testedFun(float1, float1));
    });

    it("float == integer", () => {
      assertBoxedTrue(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedTrue(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedTrue(testedFun(integer1, integer1));
    });

    it("list == list", () => {
      assertBoxedTrue(testedFun(list1, list1));
    });

    it("pid == pid", () => {
      assertBoxedTrue(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedTrue(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedTrue(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedTrue(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedTrue(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedTrue(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedTrue(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedTrue(testedFun(integer1, integer2));
    });

    it("list < list", () => {
      assertBoxedTrue(testedFun(list1, list2));
    });

    it("pid < pid", () => {
      assertBoxedTrue(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedTrue(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedTrue(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedFalse(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedFalse(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedFalse(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedFalse(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedFalse(testedFun(integer2, integer1));
    });

    it("list > list", () => {
      assertBoxedFalse(testedFun(list2, list1));
    });

    it("pid > pid", () => {
      assertBoxedFalse(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1B2));
    });

    it("map < map", () => {
      assertBoxedTrue(testedFun(mapA1, mapB1));
    });

    it("map > map", () => {
      assertBoxedFalse(testedFun(mapB1, mapA1));
    });

    it("integer < map (always)", () => {
      assertBoxedTrue(testedFun(integer1, mapA1));
    });

    it("map with a -0.0 key =< map with a 0.0 key", () => {
      assertBoxedTrue(
        testedFun(mapWithNegativeZeroKey, mapWithPositiveZeroKey),
      );
    });

    it("equal tuples holding a map with function keys", () => {
      const map = Type.map([
        [Type.anonymousFunction(0, [], contextFixture()), integer1],
        [Type.anonymousFunction(0, [], contextFixture()), integer2],
      ]);

      assertBoxedTrue(testedFun(Type.tuple([map]), Type.tuple([map])));
    });

    it("atom =< function (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());

      assertBoxedTrue(testedFun(atomA, fun1));
    });

    it("reference =< function (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());
      const reference = Type.reference("my_node@my_host", 1, [3, 2, 1]);

      assertBoxedTrue(testedFun(reference, fun1));
    });

    it("local function =< capture (always)", () => {
      const closure = Type.anonymousFunction(0, [], contextFixture());

      const capture = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(closure, capture));
    });

    it("capture =< capture", () => {
      const capture1 = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      const capture2 = Type.functionCapture(
        ":lists",
        "sort",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture1, capture2));
    });

    it("list holding an integer =< list holding a float of the same value", () => {
      assertBoxedTrue(testedFun(listWithInteger, listWithFloat));
    });

    // TODO: port, bitstring
  });

  describe("==/2", () => {
    const testedFun = Erlang["==/2"];

    it("atom == atom", () => {
      assertBoxedTrue(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedTrue(testedFun(float1, float1));
    });

    it("negative zero float == positive zero float", () => {
      assertBoxedTrue(testedFun(Type.float(-0.0), Type.float(0.0)));
    });

    it("float == integer", () => {
      assertBoxedTrue(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedTrue(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedTrue(testedFun(integer1, integer1));
    });

    it("pid == pid", () => {
      assertBoxedTrue(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedFalse(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedFalse(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedFalse(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedFalse(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedFalse(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedFalse(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedFalse(testedFun(integer1, integer2));
    });

    it("pid < pid", () => {
      assertBoxedFalse(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedFalse(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedFalse(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedFalse(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedFalse(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedFalse(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedFalse(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedFalse(testedFun(integer2, integer1));
    });

    it("pid > pid", () => {
      assertBoxedFalse(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1B2));
    });

    it("map is a subset of the other map", () => {
      assertBoxedFalse(testedFun(mapA1, mapA1B2));
    });

    it("map is a superset of the other map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1));
    });

    it("maps of the same size with different keys", () => {
      assertBoxedFalse(testedFun(mapA1, mapB1));
    });

    it("empty map == non-empty map", () => {
      assertBoxedFalse(testedFun(Type.map(), mapA1));
    });

    it("list holding an integer == list holding a float of the same value", () => {
      assertBoxedTrue(testedFun(listWithInteger, listWithFloat));
    });

    it("list holding an integer == list holding a float of a different value", () => {
      assertBoxedFalse(testedFun(listWithInteger, listWithDifferentFloat));
    });

    it("nested lists holding an integer and a float of the same value", () => {
      assertBoxedTrue(testedFun(nestedListWithInteger, nestedListWithFloat));
    });

    it("tuple holding an integer == tuple holding a float of the same value", () => {
      assertBoxedTrue(testedFun(tupleWithInteger, tupleWithFloat));
    });

    it("map value that is an integer == map value that is a float of the same value", () => {
      assertBoxedTrue(testedFun(mapA1, mapA1Float));
    });

    it("map keys that are an integer and a float of the same value", () => {
      assertBoxedFalse(testedFun(mapWithIntegerKey, mapWithFloatKey));
    });

    // TODO: reference, function, port, bitstring
  });

  describe(">/2", () => {
    const testedFun = Erlang[">/2"];

    describe("integers on both sides of 2^53", () => {
      it("MAX_SAFE_INTEGER number vs 2^53 BigInt", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2 ** 53 - 1), Type.integer(2n ** 53n)),
        );
      });

      it("2^53 BigInt vs MAX_SAFE_INTEGER number", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2n ** 53n), Type.integer(2 ** 53 - 1)),
        );
      });

      it("-(2^53) BigInt vs MIN_SAFE_INTEGER number", () => {
        assertBoxedFalse(
          testedFun(
            Type.integer(-(2n ** 53n)),
            Type.integer(Number.MIN_SAFE_INTEGER),
          ),
        );
      });

      it("equal BigInts", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2n ** 60n), Type.integer(2n ** 60n)),
        );
      });
    });

    it("atom == atom", () => {
      assertBoxedFalse(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedFalse(testedFun(float1, float1));
    });

    it("float == integer", () => {
      assertBoxedFalse(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedFalse(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedFalse(testedFun(integer1, integer1));
    });

    it("list == list", () => {
      assertBoxedFalse(testedFun(list1, list1));
    });

    it("pid == pid", () => {
      assertBoxedFalse(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedFalse(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedFalse(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedFalse(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedFalse(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedFalse(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedFalse(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedFalse(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedFalse(testedFun(integer1, integer2));
    });

    it("list < list", () => {
      assertBoxedFalse(testedFun(list1, list2));
    });

    it("pid < pid", () => {
      assertBoxedFalse(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedFalse(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedFalse(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedTrue(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedTrue(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedTrue(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedTrue(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedTrue(testedFun(integer2, integer1));
    });

    it("list > list", () => {
      assertBoxedTrue(testedFun(list2, list1));
    });

    it("pid > pid", () => {
      assertBoxedTrue(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedFalse(testedFun(mapA1B2, mapA1B2));
    });

    it("map < map", () => {
      assertBoxedFalse(testedFun(mapA1, mapB1));
    });

    it("map > map", () => {
      assertBoxedTrue(testedFun(mapB1, mapA1));
    });

    it("integer < map (always)", () => {
      assertBoxedFalse(testedFun(integer1, mapA1));
    });

    it("function > atom (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());

      assertBoxedTrue(testedFun(fun1, atomA));
    });

    it("function > reference (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());
      const reference = Type.reference("my_node@my_host", 1, [3, 2, 1]);

      assertBoxedTrue(testedFun(fun1, reference));
    });

    it("capture > local function (always)", () => {
      const closure = Type.anonymousFunction(0, [], contextFixture());

      const capture = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture, closure));
    });

    it("capture > capture", () => {
      const capture1 = Type.functionCapture(
        ":lists",
        "sort",
        1,
        [],
        contextFixture(),
      );

      const capture2 = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture1, capture2));
    });

    // TODO: port, bitstring
  });

  describe(">=/2", () => {
    const testedFun = Erlang[">=/2"];

    describe("integers on both sides of 2^53", () => {
      it("MAX_SAFE_INTEGER number vs 2^53 BigInt", () => {
        assertBoxedFalse(
          testedFun(Type.integer(2 ** 53 - 1), Type.integer(2n ** 53n)),
        );
      });

      it("2^53 BigInt vs MAX_SAFE_INTEGER number", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2n ** 53n), Type.integer(2 ** 53 - 1)),
        );
      });

      it("-(2^53) BigInt vs MIN_SAFE_INTEGER number", () => {
        assertBoxedFalse(
          testedFun(
            Type.integer(-(2n ** 53n)),
            Type.integer(Number.MIN_SAFE_INTEGER),
          ),
        );
      });

      it("equal BigInts", () => {
        assertBoxedTrue(
          testedFun(Type.integer(2n ** 60n), Type.integer(2n ** 60n)),
        );
      });
    });

    it("atom == atom", () => {
      assertBoxedTrue(testedFun(atomA, atomA));
    });

    it("float == float", () => {
      assertBoxedTrue(testedFun(float1, float1));
    });

    it("float == integer", () => {
      assertBoxedTrue(testedFun(float1, integer1));
    });

    it("integer == float", () => {
      assertBoxedTrue(testedFun(integer1, float1));
    });

    it("integer == integer", () => {
      assertBoxedTrue(testedFun(integer1, integer1));
    });

    it("list == list", () => {
      assertBoxedTrue(testedFun(list1, list1));
    });

    it("pid == pid", () => {
      assertBoxedTrue(testedFun(pid1, pid1));
    });

    it("tuple == tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple3));
    });

    it("atom < atom", () => {
      assertBoxedFalse(testedFun(atomA, atomB));
    });

    it("float < atom (always)", () => {
      assertBoxedFalse(testedFun(float1, atomA));
    });

    it("float < float", () => {
      assertBoxedFalse(testedFun(float1, float2));
    });

    it("float < integer", () => {
      assertBoxedFalse(testedFun(float1, integer2));
    });

    it("integer < atom (always)", () => {
      assertBoxedFalse(testedFun(integer1, atomA));
    });

    it("integer < float", () => {
      assertBoxedFalse(testedFun(integer1, float2));
    });

    it("integer < integer", () => {
      assertBoxedFalse(testedFun(integer1, integer2));
    });

    it("list < list", () => {
      assertBoxedFalse(testedFun(list1, list2));
    });

    it("pid < pid", () => {
      assertBoxedFalse(testedFun(pid1, pid2));
    });

    it("pid < tuple (always)", () => {
      assertBoxedFalse(testedFun(pid1, tuple3));
    });

    it("tuple < tuple", () => {
      assertBoxedFalse(testedFun(tuple2, tuple3));
    });

    it("atom > atom", () => {
      assertBoxedTrue(testedFun(atomB, atomA));
    });

    it("float > float", () => {
      assertBoxedTrue(testedFun(float2, float1));
    });

    it("float > integer", () => {
      assertBoxedTrue(testedFun(float2, integer1));
    });

    it("integer > float", () => {
      assertBoxedTrue(testedFun(integer2, float1));
    });

    it("integer > integer", () => {
      assertBoxedTrue(testedFun(integer2, integer1));
    });

    it("list > list", () => {
      assertBoxedTrue(testedFun(list2, list1));
    });

    it("pid > pid", () => {
      assertBoxedTrue(testedFun(pid2, pid1));
    });

    it("tuple > tuple", () => {
      assertBoxedTrue(testedFun(tuple3, tuple2));
    });

    it("map == map", () => {
      assertBoxedTrue(testedFun(mapA1B2, mapA1B2));
    });

    it("map < map", () => {
      assertBoxedFalse(testedFun(mapA1, mapB1));
    });

    it("map > map", () => {
      assertBoxedTrue(testedFun(mapB1, mapA1));
    });

    it("integer < map (always)", () => {
      assertBoxedFalse(testedFun(integer1, mapA1));
    });

    it("map with a -0.0 key >= map with a 0.0 key", () => {
      assertBoxedFalse(
        testedFun(mapWithNegativeZeroKey, mapWithPositiveZeroKey),
      );
    });

    it("equal tuples holding a map with function keys", () => {
      const map = Type.map([
        [Type.anonymousFunction(0, [], contextFixture()), integer1],
        [Type.anonymousFunction(0, [], contextFixture()), integer2],
      ]);

      assertBoxedTrue(testedFun(Type.tuple([map]), Type.tuple([map])));
    });

    it("function >= atom (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());

      assertBoxedTrue(testedFun(fun1, atomA));
    });

    it("function >= reference (always)", () => {
      const fun1 = Type.anonymousFunction(0, [], contextFixture());
      const reference = Type.reference("my_node@my_host", 1, [3, 2, 1]);

      assertBoxedTrue(testedFun(fun1, reference));
    });

    it("capture >= local function (always)", () => {
      const closure = Type.anonymousFunction(0, [], contextFixture());

      const capture = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture, closure));
    });

    it("capture >= capture", () => {
      const capture1 = Type.functionCapture(
        ":lists",
        "sort",
        1,
        [],
        contextFixture(),
      );

      const capture2 = Type.functionCapture(
        ":lists",
        "reverse",
        1,
        [],
        contextFixture(),
      );

      assertBoxedTrue(testedFun(capture1, capture2));
    });

    it("list holding an integer >= list holding a float of the same value", () => {
      assertBoxedTrue(testedFun(listWithInteger, listWithFloat));
    });

    // TODO: port, bitstring
  });

  describe("abs/1", () => {
    const testedFun = Erlang["abs/1"];

    it("positive float", () => {
      assert.deepStrictEqual(testedFun(Type.float(1.23)), Type.float(1.23));
    });

    it("negative float", () => {
      assert.deepStrictEqual(testedFun(Type.float(-1.23)), Type.float(1.23));
    });

    it("zero float", () => {
      assert.deepStrictEqual(testedFun(Type.float(0.0)), Type.float(0.0));
    });

    it("positive integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(123)), Type.integer(123));
    });

    it("negative integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(-123)), Type.integer(123));
    });

    it("zero integer", () => {
      assert.deepStrictEqual(testedFun(Type.integer(0)), Type.integer(0));
    });

    it("integer at -2^53", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-(2n ** 53n))),
        Type.integer(2n ** 53n),
      );
    });

    it("large positive integer", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(123456789012345678901234567890n)),
        Type.integer(123456789012345678901234567890n),
      );
    });

    it("large negative integer", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-123456789012345678901234567890n)),
        Type.integer(123456789012345678901234567890n),
      );
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["abs/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("abs", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("alias/1", () => {
    const alias = Erlang["alias/1"];
    const send = Erlang["send/2"];

    // The options as a list of atoms.
    const options = (...names) =>
      Type.list(names.map((name) => Type.atom(name)));

    // Sends two messages to an alias made with the options, and returns how many of them came.
    function countDelivered(opts) {
      const ref = alias(opts);
      const {mailbox} = Scheduler.current();
      const count = mailbox.length;

      send(ref, integer1);
      send(ref, integer2);

      return mailbox.length - count;
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns a new reference each time", () => {
      const ref1 = alias(options());
      const ref2 = alias(options());

      assert.isTrue(Type.isReference(ref1));
      assert.isFalse(Interpreter.isStrictlyEqual(ref1, ref2));
    });

    it("makes an alias that takes any number of messages by default", () => {
      assert.strictEqual(countDelivered(options()), 2);
    });

    it("explicit_unalias", () => {
      assert.strictEqual(countDelivered(options("explicit_unalias")), 2);
    });

    it("reply makes an alias that takes one message", () => {
      assert.strictEqual(countDelivered(options("reply")), 1);
    });

    it("the last one of explicit_unalias and reply wins", () => {
      assert.strictEqual(
        countDelivered(options("reply", "explicit_unalias")),
        2,
      );

      assert.strictEqual(
        countDelivered(options("explicit_unalias", "reply")),
        1,
      );
    });

    it("priority goes with either mode", () => {
      assert.strictEqual(countDelivered(options("priority")), 2);
      assert.strictEqual(countDelivered(options("reply", "priority")), 1);
    });

    // Client-only
    it("keeps whether priority was given", () => {
      assert.isTrue(Scheduler.lookupAlias(alias(options("priority"))).priority);

      assert.isFalse(Scheduler.lookupAlias(alias(options())).priority);
    });

    it("raises ArgumentError if an option is invalid", () => {
      for (const option of [
        atomA,
        Type.atom("demonitor"),
        Type.tuple([Type.atom("alias"), Type.atom("reply")]),
        integer1,
      ]) {
        assertBoxedError(
          () => alias(Type.list([Type.atom("reply"), option])),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid option in list"),
        );
      }
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => alias(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is an improper list", () => {
      assertBoxedError(
        () => alias(Type.improperList([Type.atom("reply"), atomA])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => alias(atomA)).stacktrace, [
        ertsErrorFrame("alias", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [options(), atomA]) {
        assert.throw(
          () => alias(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("and/2", () => {
    const andFun = Erlang["and/2"];

    it("true and true", () => {
      assertBoxedTrue(andFun(Type.boolean(true), Type.boolean(true)));
    });

    it("true and false", () => {
      assertBoxedFalse(andFun(Type.boolean(true), Type.boolean(false)));
    });

    it("false and true", () => {
      assertBoxedFalse(andFun(Type.boolean(false), Type.boolean(true)));
    });

    it("false and false", () => {
      assertBoxedFalse(andFun(Type.boolean(false), Type.boolean(false)));
    });

    it("raises ArgumentError if the first argument is not a boolean", () => {
      assertBoxedError(
        () => andFun(atomAbc, Type.boolean(true)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not a boolean", () => {
      assertBoxedError(
        () => andFun(Type.boolean(true), atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the first argument decides the result but the second is not a boolean", () => {
      assertBoxedError(
        () => andFun(Type.boolean(false), Type.integer(1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        andFun(Type.integer(1), Type.boolean(true));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("and", Type.list([Type.integer(1), Type.boolean(true)])),
      ]);
    });
  });

  describe("append_element/2", () => {
    const append_element = Erlang["append_element/2"];

    it("appends an element to an empty tuple", () => {
      const result = append_element(Type.tuple(), Type.integer(1));

      assert.deepStrictEqual(result, Type.tuple([Type.integer(1)]));
    });

    it("appends an element to a single-element tuple", () => {
      const result = append_element(
        Type.tuple([Type.integer(1)]),
        Type.integer(2),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(1), Type.integer(2)]),
      );
    });

    it("appends an element to a tuple with multiple elements", () => {
      const result = append_element(
        Type.tuple([Type.atom("one"), Type.atom("two")]),
        Type.atom("three"),
      );

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.atom("one"), Type.atom("two"), Type.atom("three")]),
      );
    });

    it("raises ArgumentError if the first argument is not a tuple", () => {
      assertBoxedError(
        () => append_element(Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a tuple"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["append_element/2"](Type.atom("abc"), Type.atom("x"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "append_element",
          Type.list([Type.atom("abc"), Type.atom("x")]),
        ),
      ]);
    });
  });

  describe("apply/2", () => {
    const apply = Erlang["apply/2"];

    const funNoArgs = Type.anonymousFunction(
      0,
      [
        {
          params: (_context) => [],
          guards: [],
          body: (_context) => Type.integer(42),
        },
      ],
      contextFixture(),
    );

    const funSingleArg = Type.anonymousFunction(
      1,
      [
        {
          params: (_context) => [Type.variablePattern("x")],
          guards: [],
          body: (context) => Erlang["+/2"](context.vars.x, Type.integer(10)),
        },
      ],
      contextFixture(),
    );

    const funMultipleArgs = Type.anonymousFunction(
      2,
      [
        {
          params: (_context) => [
            Type.variablePattern("a"),
            Type.variablePattern("b"),
          ],
          guards: [],
          body: (context) => Erlang["+/2"](context.vars.a, context.vars.b),
        },
      ],
      contextFixture(),
    );

    it("calls anonymous function with no arguments", () => {
      const args = Type.list();
      const result = apply(funNoArgs, args);

      assert.deepStrictEqual(result, Type.integer(42));
    });

    it("calls anonymous function with a single argument", () => {
      const args = Type.list([Type.integer(5)]);
      const result = apply(funSingleArg, args);

      assert.deepStrictEqual(result, Type.integer(15));
    });

    it("calls anonymous function with multiple arguments", () => {
      const args = Type.list([Type.integer(1), Type.integer(2)]);
      const result = apply(funMultipleArgs, args);

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("raises BadFunctionError if the first argument is not a function", () => {
      const fun = Type.atom("not_a_function");

      assertBoxedError(
        () => apply(fun, Type.list()),
        "BadFunctionError",
        buildBadFunctionErrorMsg(fun),
      );
    });

    it("raises ArgumentError if the second argument is not a list", () => {
      assertBoxedError(
        () => apply(funNoArgs, Type.atom("not_a_list")),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not a proper list", () => {
      const args = Type.improperList([Type.integer(1), Type.integer(2)]);

      assertBoxedError(
        () => apply(funMultipleArgs, args),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises BadArityError if arity doesn't match", () => {
      const args = Type.list([Type.integer(1)]);

      assertBoxedError(
        () => apply(funMultipleArgs, args),
        "BadArityError",
        buildBadArityErrorMsg(funMultipleArgs, Type.listToArray(args)),
      );
    });

    // Client-only, with no Elixir consistency twin - nothing on the server waits.
    it("raises when the fun waits", () => {
      const fun = waitingFunFixture(["elem"], (_context) => Type.integer(0));

      assertCallbackCantWaitError(() =>
        Erlang["apply/2"](fun, Type.list([Type.integer(1)])),
      );
    });

    // Frame tests are client-only: the trace is the BEAM's own on the server.
    describe("frames", () => {
      afterEach(() => {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      });

      it("shows no frame of its own while the fun runs", () => {
        let framesDuringCall;

        const fun = syncFunFixture(["a"], (_context) => {
          framesDuringCall = CallStack.snapshot();
          return Type.atom("ok");
        });

        const callerFrame = buildFrame("my_module", "my_fun");
        CallStack.push(callerFrame);
        globalThis.Hologram.config.stacktraces = true;

        wrapPort("apply", 2)(fun, Type.list([Type.integer(1)]));

        assert.notInclude(
          framesDuringCall.map((frame) => frame.function),
          "apply",
        );

        assert.equal(framesDuringCall.at(-1), callerFrame);
      });

      it("keeps the caller a tail call hid when the first argument is not a function", () => {
        const callerFrame = buildFrame("my_module", "my_fun", true);

        const error = raiseWithFrames(() => {
          CallStack.push(callerFrame);
          wrapPort("apply", 2)(Type.atom("not_a_function"), Type.list());
        });

        assert.isFalse(callerFrame.hidden);
        assert.equal(error.stacktrace.at(-1).function, "my_fun");
      });

      it("keeps the caller a tail call hid when the second argument is not a proper list", () => {
        const callerFrame = buildFrame("my_module", "my_fun", true);
        const fun = syncFunFixture(["a"], (_context) => Type.atom("ok"));

        const error = raiseWithFrames(() => {
          CallStack.push(callerFrame);
          wrapPort("apply", 2)(
            fun,
            Type.improperList([Type.integer(1), Type.integer(2)]),
          );
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["apply", "my_fun"],
        );
      });

      it("keeps the caller a tail call hid when the fun's arity doesn't match", () => {
        const callerFrame = buildFrame("my_module", "my_fun", true);
        const fun = syncFunFixture(["a", "b"], (_context) => Type.atom("ok"));

        const error = raiseWithFrames(() => {
          CallStack.push(callerFrame);
          wrapPort("apply", 2)(fun, Type.list([Type.integer(1)]));
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["my_fun"],
        );
      });

      it("shows no frame of its own when the first argument is not a function", () => {
        const error = raiseWithFrames(() => {
          CallStack.push(buildFrame("my_module", "my_outer_fun"));
          CallStack.push(buildFrame("my_module", "my_fun"));
          wrapPort("apply", 2)(Type.atom("not_a_function"), Type.list());
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["my_fun", "my_outer_fun"],
        );
      });

      it("keeps the frame the caller returns to when no tail call hid the caller", () => {
        const fun = syncFunFixture(["a", "b"], (_context) => Type.atom("ok"));

        const error = raiseWithFrames(() => {
          CallStack.push(buildFrame("my_module", "my_outer_fun"));
          CallStack.push(buildFrame("my_module", "my_fun"));
          wrapPort("apply", 2)(fun, Type.list([Type.integer(1)]));
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["my_fun", "my_outer_fun"],
        );
      });

      // The BEAM keeps the caller at the call's line, as its frame stands
      // there. The BEAM's interpreter keeps the frame the caller returns to
      // as well, and Hologram follows it.
      it("keeps the frame the caller returns to when a tail call hid the caller", () => {
        const fun = syncFunFixture(["a", "b"], (_context) => Type.atom("ok"));

        for (const args of [
          [Type.atom("not_a_function"), Type.list()],
          [fun, Type.list([Type.integer(1)])],
        ]) {
          const error = raiseWithFrames(() => {
            CallStack.push(buildFrame("my_module", "my_outermost_fun"));
            CallStack.push(buildFrame("my_module", "my_outer_fun"));
            CallStack.push(buildFrame("my_module", "my_fun", true));
            wrapPort("apply", 2)(...args);
          });

          assert.deepStrictEqual(
            error.stacktrace.map((frame) => frame.function),
            ["my_fun", "my_outer_fun", "my_outermost_fun"],
          );
        }
      });

      it("keeps the caller a tail call hid when only another version of the fun's module is there", () => {
        const fun = pendingFunFixture("apply_test_other_version");
        defineLambdaFixture("apply_test_other_version", 54321);

        const error = raiseWithFrames(() => {
          CallStack.push(buildFrame("my_module", "my_outer_fun"));
          CallStack.push(buildFrame("my_module", "my_fun", true));
          wrapPort("apply", 2)(fun, Type.list([Type.integer(1)]));
        });

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.value,
          Type.tuple([Type.atom("badfun"), fun]),
        );

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["my_fun", "my_outer_fun"],
        );
      });

      it("shows the fun in place of the caller a tail call hid when the fun's code isn't there", () => {
        const fun = pendingFunFixture("apply_test_no_module");
        const args = Type.list([Type.integer(1)]);

        const error = raiseWithFrames(() => {
          CallStack.push(buildFrame("my_module", "my_outer_fun"));
          CallStack.push(buildFrame("my_module", "my_fun", true));
          wrapPort("apply", 2)(fun, args);
        });

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(error.value, Type.atom("undef"));

        assert.deepStrictEqual(
          Type.listHead(Interpreter.boxStacktrace(error)),
          Type.tuple([fun, args, Type.list()]),
        );

        assert.deepStrictEqual(
          error.stacktrace.slice(1).map((frame) => frame.function),
          ["my_outer_fun"],
        );
      });
    });

    // Client-only, with no Elixir consistency twin - on the server a fun has no pending code.
    it("calls a compiled fun whose code is registered after it was restored", () => {
      const fun = pendingFunFixture("apply_test_registered");
      defineLambdaFixture("apply_test_registered", 12345);

      assert.deepStrictEqual(
        apply(fun, Type.list([Type.integer(1)])),
        Type.tuple([Type.integer(1), Type.atom("a")]),
      );
    });

    // Client-only, like the test above.
    it("raises BadArityError when a compiled fun without code gets the wrong number of args", () => {
      const fun = pendingFunFixture("apply_test_no_module");

      assertBoxedError(
        () => apply(fun, Type.list()),
        "BadArityError",
        buildBadArityErrorMsg(fun, []),
      );
    });
  });

  // The server has no async version, so these have no Elixir consistency
  // tests: the sync version's tests cover the behavior the two share.
  describe("apply@async/2", () => {
    const apply = Erlang["apply@async/2"];

    const body = (context) => Erlang["+/2"](context.vars.a, context.vars.b);
    const args = Type.list([Type.integer(1), Type.integer(2)]);

    it("calls a callback that returns a value", async () => {
      const fun = syncFunFixture(["a", "b"], body);

      assert.deepStrictEqual(await apply(fun, args), Type.integer(3));
    });

    it("waits for a callback that returns a promise", async () => {
      const fun = asyncFunFixture(["a", "b"], body);

      assert.deepStrictEqual(await apply(fun, args), Type.integer(3));
    });

    it("raises BadFunctionError if the first argument is not a function", async () => {
      await assertBoxedErrorAsync(
        () => apply(Type.atom("not_a_function"), Type.list()),
        "BadFunctionError",
        buildBadFunctionErrorMsg(Type.atom("not_a_function")),
      );
    });

    it("raises ArgumentError if the second argument is not a proper list", async () => {
      const fun = asyncFunFixture(["a", "b"], body);

      await assertBoxedErrorAsync(
        () => apply(fun, Type.improperList([Type.integer(1), Type.integer(2)])),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises BadArityError if arity doesn't match", async () => {
      const fun = asyncFunFixture(["a", "b"], body);
      const oneArg = Type.list([Type.integer(1)]);

      await assertBoxedErrorAsync(
        () => apply(fun, oneArg),
        "BadArityError",
        buildBadArityErrorMsg(fun, Type.listToArray(oneArg)),
      );
    });

    it("calls a compiled fun whose code is registered after it was restored", async () => {
      const fun = pendingFunFixture("apply_async_test_registered");
      defineLambdaFixture("apply_async_test_registered", 12345);

      assert.deepStrictEqual(
        await apply(fun, Type.list([Type.integer(1)])),
        Type.tuple([Type.integer(1), Type.atom("a")]),
      );
    });

    it("raises BadFunctionError when only another version of the fun's module is there", async () => {
      const fun = pendingFunFixture("apply_async_test_other_version");
      defineLambdaFixture("apply_async_test_other_version", 54321);

      const callerFrame = buildFrame("my_module", "my_fun", true);
      CallStack.push(callerFrame);

      try {
        await assertBoxedErrorAsync(
          () => apply(fun, Type.list([Type.integer(1)])),
          "BadFunctionError",
          buildBadFunctionErrorMsg(fun),
        );
      } finally {
        CallStack.reset();
      }

      assert.isFalse(callerFrame.hidden);
    });

    it("raises UndefinedFunctionError when the fun's code isn't there", async () => {
      const fun = pendingFunFixture("apply_async_test_no_module");

      const callerFrame = buildFrame("my_module", "my_fun", true);
      CallStack.push(callerFrame);

      try {
        await assertBoxedErrorAsync(
          () => apply(fun, Type.list([Type.integer(1)])),
          "UndefinedFunctionError",
          "undefined function",
        );
      } finally {
        CallStack.reset();
      }

      assert.isTrue(callerFrame.hidden);
    });

    it("shows no frame of its own while the fun runs", async () => {
      let framesDuringCall;

      const fun = syncFunFixture(["a", "b"], (_context) => {
        framesDuringCall = CallStack.snapshot();
        return Type.atom("ok");
      });

      const callerFrame = buildFrame("my_module", "my_fun");
      CallStack.push(callerFrame);
      globalThis.Hologram.config.stacktraces = true;

      try {
        Interpreter.defineAsyncErlangFunction(
          "erlang",
          "apply",
          2,
          Erlang["apply@async/2"],
        );

        await globalThis.Erlang["apply@async/2"](fun, args);
      } finally {
        globalThis.Erlang["apply@async/2"] = apply;
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      assert.notInclude(
        framesDuringCall.map((frame) => frame.function),
        "apply",
      );

      assert.equal(framesDuringCall.at(-1), callerFrame);
    });

    it("keeps the caller a tail call hid when the fun's arity doesn't match", async () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);
      const fun = asyncFunFixture(["a", "b"], body);

      CallStack.push(callerFrame);
      globalThis.Hologram.config.stacktraces = true;

      let error;

      try {
        Interpreter.defineAsyncErlangFunction(
          "erlang",
          "apply",
          2,
          Erlang["apply@async/2"],
        );

        await globalThis.Erlang["apply@async/2"](
          fun,
          Type.list([Type.integer(1)]),
        );
      } catch (caught) {
        error = caught;
      } finally {
        globalThis.Erlang["apply@async/2"] = apply;
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => frame.function),
        ["my_fun"],
      );
    });

    it("keeps the frame the caller returns to when a tail call hid the caller", async () => {
      CallStack.push(buildFrame("my_module", "my_outer_fun"));
      CallStack.push(buildFrame("my_module", "my_fun", true));
      globalThis.Hologram.config.stacktraces = true;

      let error;

      try {
        Interpreter.defineAsyncErlangFunction(
          "erlang",
          "apply",
          2,
          Erlang["apply@async/2"],
        );

        await globalThis.Erlang["apply@async/2"](
          Type.atom("not_a_function"),
          Type.list(),
        );
      } catch (caught) {
        error = caught;
      } finally {
        globalThis.Erlang["apply@async/2"] = apply;
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      }

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => frame.function),
        ["my_fun", "my_outer_fun"],
      );
    });
  });

  describe("apply/3", () => {
    const apply = Erlang["apply/3"];

    const module = Type.alias(
      "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
    );

    const fun = Type.atom("fun_0");
    const args = Type.list();

    it("invokes a function with no params", () => {
      const result = apply(module, fun, args);
      const expected = Type.integer(123);

      assert.deepStrictEqual(result, expected);
    });

    it("invokes a function with a single param", () => {
      const fun = Type.atom("fun_1");
      const args = Type.list([Type.integer(9)]);
      const result = apply(module, fun, args);
      const expected = Type.integer(109);

      assert.deepStrictEqual(result, expected);
    });

    it("invokes a function with multiple params", () => {
      const fun = Type.atom("fun_2");
      const args = Type.list([Type.integer(3), Type.integer(4)]);
      const result = apply(module, fun, args);
      const expected = Type.integer(7);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      const module = Type.integer(123);

      const expectedMessage =
        "you attempted to apply a function named :fun_0 on 123. If you are using Kernel.apply/3, make sure the module is an atom. If you are using the dot syntax, such as module.function(), make sure the left-hand side of the dot is an atom representing a module";

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        expectedMessage,
      );
    });

    it("raises ArgumentError if the first argument is not an atom and the args list is not empty", () => {
      const module = Type.integer(123);
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      const expectedMessage =
        "you attempted to apply a function on 123. Modules (the first argument of apply) must always be an atom";

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        expectedMessage,
      );
    });

    it("raises ArgumentError if the first argument is a map with an anonymous function under the function name", () => {
      const anonFun = Type.anonymousFunction(
        0,
        [
          {
            params: (_context) => [],
            guards: [],
            body: (_context) => Type.integer(123),
          },
        ],
        contextFixture(),
      );

      const module = Type.map([[Type.atom("my_fun"), anonFun]]);
      const fun = Type.atom("my_fun");

      const expectedMessage =
        "you attempted to apply a function named :my_fun on a map/struct. If you are using Kernel.apply/3, make sure the module is an atom. If you are trying to invoke an anonymous function in a map/struct, add a dot between the function name and the parenthesis: map.my_fun.()";

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        expectedMessage,
      );
    });

    it("raises ArgumentError if the first argument is a map with a non-function value under the function name", () => {
      const module = Type.map([[Type.atom("my_fun"), Type.integer(123)]]);
      const fun = Type.atom("my_fun");

      const expectedMessage =
        "you attempted to apply a function named :my_fun on a map/struct. If you are using Kernel.apply/3, make sure the module is an atom. If you are using the dot syntax, ensure there are no parentheses after the field name, such as map.my_fun";

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        expectedMessage,
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      const fun = Type.integer(123);

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not a list", () => {
      const args = Type.integer(123);

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument is not a proper list", () => {
      const fun = Type.atom("fun_2");
      const args = Type.improperList([Type.integer(1), Type.integer(2)]);

      assertBoxedError(
        () => apply(module, fun, args),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises UndefinedFunctionError if the module doesn't exist", () => {
      const module = Type.alias("NonexistentModule");
      const fun = Type.atom("fun_2");
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      assertBoxedError(
        () => apply(module, fun, args),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(module, "fun_2", 2, false),
      );
    });

    it("raises UndefinedFunctionError if the function doesn't exist", () => {
      const fun = Type.atom("nonexistent_fun");
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      assertBoxedError(
        () => apply(module, fun, args),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(module, "nonexistent_fun", 2),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["apply/3"](Type.atom("m"), Type.atom("f"), Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "apply",
          Type.list([Type.atom("m"), Type.atom("f"), Type.atom("bad")]),
        ),
      ]);
    });

    // Frame tests are client-only: the trace is the BEAM's own on the server.
    describe("frames", () => {
      afterEach(() => {
        globalThis.Hologram.config.stacktraces = false;
        CallStack.reset();
      });

      it("shows no frame of its own while the function runs", () => {
        let framesDuringCall;

        Interpreter.defineErlangFunction(
          "apply_frames_probe",
          "snap",
          0,
          () => {
            framesDuringCall = CallStack.snapshot();
            return Type.atom("ok");
          },
        );

        const callerFrame = buildFrame("my_module", "my_fun");
        CallStack.push(callerFrame);
        globalThis.Hologram.config.stacktraces = true;

        wrapPort("apply", 3)(
          Type.atom("apply_frames_probe"),
          Type.atom("snap"),
          Type.list(),
        );

        assert.deepStrictEqual(
          framesDuringCall.map((frame) => frame.function),
          ["snap", "my_fun"],
        );
      });

      it("keeps the caller a tail call hid when an argument is invalid", () => {
        const callerFrame = buildFrame("my_module", "my_fun", true);

        const error = raiseWithFrames(() => {
          CallStack.push(callerFrame);
          wrapPort("apply", 3)(
            Type.integer(1),
            Type.atom("my_fun"),
            Type.list(),
          );
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["apply", "my_fun"],
        );
      });

      it("keeps the caller a tail call hid when it calls exit/1, throw/1 or error/1,2,3", () => {
        const reason = Type.atom("my_reason");

        const calls = [
          ["exit", [reason]],
          ["throw", [reason]],
          ["error", [reason]],
          ["error", [reason, Type.atom("none")]],
          ["error", [reason, Type.atom("none"), Type.list()]],
        ];

        for (const [name, args] of calls) {
          CallStack.reset();

          const callerFrame = buildFrame("my_module", "my_fun", true);

          const error = raiseWithFrames(() => {
            CallStack.push(callerFrame);

            wrapPort("apply", 3)(
              Type.atom("erlang"),
              Type.atom(name),
              Type.list(args),
            );
          });

          assert.isFalse(callerFrame.hidden);
          assert.equal(error.stacktrace.at(-1).function, "my_fun");
        }
      });

      it("leaves the caller a tail call hid hidden when it calls another function", () => {
        const calls = [
          ["atom_to_list", [Type.integer(1)]],
          ["error", [1, 2, 3, 4].map(Type.integer)],
        ];

        for (const [name, args] of calls) {
          CallStack.reset();

          const callerFrame = buildFrame("my_module", "my_fun", true);

          raiseWithFrames(() => {
            CallStack.push(callerFrame);

            wrapPort("apply", 3)(
              Type.atom("erlang"),
              Type.atom(name),
              Type.list(args),
            );
          });

          assert.isTrue(callerFrame.hidden);
        }
      });
    });
  });

  describe("atom_to_binary/2", () => {
    const atom = Type.atom("全息图");
    const encoding = Type.atom("utf8");
    const testedFun = Erlang["atom_to_binary/2"];

    it("utf8 encoding", () => {
      const result = testedFun(atom, encoding);

      assert.deepStrictEqual(result, Type.bitstring("全息图"));
    });

    it("raises ArgumentError if the first arg is not an atom", () => {
      assertBoxedError(
        () => testedFun(Type.integer(123), encoding),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    // TODO: remove this test when other encodings are implemented
    it("raises ArgumentError if the second arg is not equal to :utf8", () => {
      assert.throw(
        () => testedFun(atom, Type.atom("latin1")),
        HologramInterpreterError,
        "encodings other than utf8 are not yet implemented in Hologram",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["atom_to_binary/2"](Type.integer(1), Type.atom("utf8"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "atom_to_binary",
          Type.list([Type.integer(1), Type.atom("utf8")]),
        ),
      ]);
    });
  });

  describe("atom_to_list/1", () => {
    const atom_to_list = Erlang["atom_to_list/1"];

    it("empty atom", () => {
      const result = atom_to_list(Type.atom(""));
      assert.deepStrictEqual(result, Type.list());
    });

    it("ASCII atom", () => {
      const result = atom_to_list(Type.atom("abc"));

      assert.deepStrictEqual(
        result,
        Type.list([Type.integer(97), Type.integer(98), Type.integer(99)]),
      );
    });

    it("Unicode atom", () => {
      const result = atom_to_list(Type.atom("全息图"));

      assert.deepStrictEqual(
        result,
        Type.list([
          Type.integer(20840),
          Type.integer(24687),
          Type.integer(22270),
        ]),
      );
    });

    it("not an atom", () => {
      assertBoxedError(
        () => atom_to_list(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["atom_to_list/1"](Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("atom_to_list", Type.list([Type.integer(1)])),
      ]);
    });
  });

  describe("band/2", () => {
    const testedFun = Erlang["band/2"];

    it("valid arguments", () => {
      // 5 = 0b00000101, 3 = 0b00000011, 1 = 0b00000001
      const result = testedFun(integer5, integer3);

      assert.deepStrictEqual(result, integer1);
    });

    it("both arguments are zero", () => {
      // 0 = 0b00000000
      const result = testedFun(integer0, integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("left argument is zero", () => {
      // 0 = 0b00000000, 5 = 0b00000101
      const result = testedFun(integer0, integer5);

      assert.deepStrictEqual(result, integer0);
    });

    it("right argument is zero", () => {
      // 5 = 0b00000101, 0 = 0b00000000
      const result = testedFun(integer5, integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("left argument is negative", () => {
      // -5 = 0b11111011, 15 = 0b00001111, 11 = 0b00001011
      const left = Type.integer(-5);
      const result = testedFun(left, integer15);

      assert.deepStrictEqual(result, integer11);
    });

    it("right argument is negative", () => {
      // 15 = 0b00001111, -5 = 0b11111011, 11 = 0b00001011
      const right = Type.integer(-5);
      const result = testedFun(integer15, right);

      assert.deepStrictEqual(result, integer11);
    });

    it("arguments above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      // 805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      // 457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      // 146_402_730_743_726_600 = 0b001000001000001000001000001000001000001000001000001000001000
      const left = Type.integer(805_215_019_090_496_300n);
      const right = Type.integer(457_508_533_574_145_625n);
      const expected = Type.integer(146_402_730_743_726_600n);
      const result = testedFun(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      //   -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      //   -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      // -1_006_518_773_863_120_376 = 0b1111001000001000001000001000001000001000001000001000001000001000
      const left = Type.integer(-347_706_485_516_350_676n);
      const right = Type.integer(-695_412_971_032_701_351n);
      const expected = Type.integer(-1_006_518_773_863_120_376n);
      const result = testedFun(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("result crossing JS Number.MAX_SAFE_INTEGER", () => {
      // (2 ** 60 + 5) band (2 ** 61 + 3) == 1
      const result = testedFun(
        Type.integer(2n ** 60n + 5n),
        Type.integer(2n ** 61n + 3n),
      );

      assert.deepStrictEqual(result, integer1);
    });

    // Subtracted from the operand, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const integer = Type.integer(3n - 2n ** 4_194_240n);

      const result = testedFun(integer, Type.integer(-2));

      assert.deepStrictEqual(Erlang["-/2"](integer, result), integer1);
    });

    // The BEAM gives a broken term here instead of raising, so there's no consistency test for it
    // or for the error frame below.
    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const min = Type.integer(1n - 2n ** 4_194_240n);
      const power = Type.integer(-(2n ** 4_194_239n));

      assertBoxedError(
        () => testedFun(min, power),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(float5, integer3),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.band(5.0, 3)",
      );
    });

    it("raises ArithmeticError if the second argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(integer5, float3),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.band(5, 3.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.float(5.0), Type.integer(3));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("band", Type.list([Type.float(5.0), Type.integer(3)])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const min = Type.integer(1n - 2n ** 4_194_240n);
      const power = Type.integer(-(2n ** 4_194_239n));

      let caught;

      try {
        testedFun(min, power);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;

      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame(
        "band",
        null,
      );

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(
        Interpreter.isStrictlyEqual(arityOrArgs, Type.list([min, power])),
      );
    });
  });

  // Private in OTP, so it has no Elixir consistency tests.
  describe("big_binary_to_int/2", () => {
    const big_binary_to_int = Erlang["big_binary_to_int/2"];

    it("integer within the size limit", () => {
      const result = big_binary_to_int(
        Type.bitstring("-123456789012345678901234567890"),
        Type.integer(10),
      );

      assert.deepStrictEqual(
        result,
        Type.integer(-123456789012345678901234567890n),
      );
    });

    it("integer past the size limit", () => {
      const result = big_binary_to_int(
        Type.bitstring("1" + "0".repeat(1_048_560)),
        Type.integer(16),
      );

      assert.deepStrictEqual(result, Type.atom("system_limit"));
    });

    it("invalid character", () => {
      const result = big_binary_to_int(
        Type.bitstring("123456789012345678901234567890x"),
        Type.integer(10),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("binary_part/3", () => {
    const binary_part = Erlang["binary_part/3"];

    it("subject is a text binary", () => {
      const subject = Bitstring.fromText("mygoldfish");
      const result = binary_part(subject, Type.integer(6), Type.integer(4));
      const expected = Bitstring.fromText("fish");

      assertBoxedStrictEqual(result, expected);
    });

    it("subject is a byte binary", () => {
      const binary = Bitstring.fromBytes([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      const result = binary_part(binary, Type.integer(4), Type.integer(2));
      const expected = Bitstring.fromBytes([5, 6]);

      assertBoxedStrictEqual(result, expected);
    });

    it("subject is empty", () => {
      const binary = Bitstring.fromText("");
      const result = binary_part(binary, Type.integer(0), Type.integer(0));
      const expected = Bitstring.fromText("");

      assertBoxedStrictEqual(result, expected);
    });

    it("subject contains multi-byte unicode characters", () => {
      // The character "á" is represented in UTF-8 as two bytes: [195, 161]
      const binary = Bitstring.fromText("á");
      const result = binary_part(binary, Type.integer(0), Type.integer(1));
      const expected = Bitstring.fromBytes([195]);

      assertBoxedStrictEqual(result, expected);
    });

    it("start is zero", () => {
      const binary = Bitstring.fromText("goldfish");
      const result = binary_part(binary, Type.integer(0), Type.integer(4));
      const expected = Bitstring.fromText("gold");

      assertBoxedStrictEqual(result, expected);
    });

    it("start is at the end of the binary", () => {
      const binary = Bitstring.fromText("goldfish");
      const result = binary_part(binary, Type.integer(8), Type.integer(-4));
      const expected = Bitstring.fromText("fish");

      assertBoxedStrictEqual(result, expected);
    });

    it("length is negative", () => {
      const binary = Bitstring.fromText("golden retriever");
      const result = binary_part(binary, Type.integer(16), Type.integer(-9));
      const expected = Bitstring.fromText("retriever");

      assertBoxedStrictEqual(result, expected);
    });

    it("length is zero", () => {
      const binary = Bitstring.fromText("goldfish");
      const result = binary_part(binary, Type.integer(2), Type.integer(0));
      const expected = Bitstring.fromText("");

      assertBoxedStrictEqual(result, expected);
    });

    it("from the middle of the binary", () => {
      const binary = Bitstring.fromText("golden retriever");
      const result = binary_part(binary, Type.integer(7), Type.integer(9));
      const expected = Bitstring.fromText("retriever");

      assertBoxedStrictEqual(result, expected);
    });

    it("takes whole binary", () => {
      const binary = Bitstring.fromText("goldfish");
      const result = binary_part(binary, Type.integer(0), Type.integer(8));
      const expected = Bitstring.fromText("goldfish");

      assertBoxedStrictEqual(result, expected);
    });

    it("takes whole binary reversed", () => {
      const binary = Bitstring.fromText("goldfish");
      const result = binary_part(binary, Type.integer(8), Type.integer(-8));
      const expected = Bitstring.fromText("goldfish");

      assertBoxedStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first argument is not a bitstring", () => {
      assertBoxedError(
        () => binary_part(Type.atom("abc"), Type.integer(1), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the first argument is a non-binary bitstring", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring([1, 0, 1]),
            Type.integer(1),
            Type.integer(2),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the second argument is not an integer", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.float(1.0),
            Type.integer(2),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is negative", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(-1),
            Type.integer(2),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the second argument is larger than the size of the first argument", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(9),
            Type.integer(2),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the second argument is zero and third argument is larger than the size of the first argument", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(0),
            Type.integer(9),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError if the third argument is not an integer", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(1),
            Type.float(2.0),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError if the third argument is positive and the second and third arguments summed is larger than the size of the first argument", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(1),
            Type.integer(8),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError if the third argument is negative and the second and third arguments summed is smaller than zero", () => {
      assertBoxedError(
        () =>
          binary_part(
            Type.bitstring("goldfish"),
            Type.integer(4),
            Type.integer(-5),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["binary_part/3"](
          Type.bitstring("abc"),
          Type.atom("a"),
          Type.integer(1),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "binary_part",
          Type.list([Type.bitstring("abc"), Type.atom("a"), Type.integer(1)]),
        ),
      ]);
    });

    describe("client-only behaviour", () => {
      it("replaces a lone surrogate in the subject's text with U+FFFD for the whole range", () => {
        // The lone surrogate takes 3 bytes.
        const result = binary_part(
          Bitstring.fromText("a\ud800"),
          Type.integer(0),
          Type.integer(4),
        );

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  describe("binary_to_atom/2", () => {
    const binary_to_atom = Erlang["binary_to_atom/2"];
    const encoding = Type.atom("utf8");

    it("converts a binary bitstring to an already existing atom", () => {
      const binary = Type.bitstring("Elixir.Kernel");
      const result = binary_to_atom(binary, encoding);

      assert.deepStrictEqual(result, Type.alias("Kernel"));
    });

    it("converts a binary bitstring to a not existing yet atom", () => {
      const randomStr = `${Math.random()}`;
      const binary = Type.bitstring(randomStr);
      const result = binary_to_atom(binary, encoding);

      assert.deepStrictEqual(result, Type.atom(randomStr));
    });

    it("keeps a leading byte order mark", () => {
      const binary = Bitstring.fromBytes([0xef, 0xbb, 0xbf, 0x61]);
      const result = binary_to_atom(binary, encoding);

      assert.deepStrictEqual(result, Type.atom("\uFEFFa"));
    });

    // Client-only, Elixir can't build a string holding a lone surrogate
    it("takes a lone surrogate as U+FFFD", () => {
      const result = binary_to_atom(Type.bitstring("a\uD83D"), encoding);

      assert.deepStrictEqual(result, Type.atom("a\uFFFD"));
    });

    it("raises ArgumentError if the first argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => binary_to_atom(Type.bitstring([1, 0, 1]), encoding),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentErorr if the first argument is not a bitstring", () => {
      assertBoxedError(
        () => binary_to_atom(Type.atom("abc"), encoding),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the first argument is not valid UTF-8", () => {
      const invalidBytes = [
        [0xff],
        [0xc0, 0x80],
        [0xed, 0xa0, 0x80],
        [0x61, 0xc3],
      ];

      for (const bytes of invalidBytes) {
        assertBoxedError(
          () => binary_to_atom(Bitstring.fromBytes(bytes), encoding),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid UTF8 encoding"),
        );
      }
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["binary_to_atom/2"](Type.integer(1), Type.atom("utf8"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "binary_to_atom",
          Type.list([Type.integer(1), Type.atom("utf8")]),
        ),
      ]);
    });
  });

  describe("binary_to_existing_atom/2", () => {
    const binary_to_existing_atom = Erlang["binary_to_existing_atom/2"];
    const encoding = Type.atom("utf8");

    it("delegates to binary_to_atom/2", () => {
      const randomStr = `${Math.random()}`;
      const binary = Type.bitstring(randomStr);

      const result = binary_to_existing_atom(binary, encoding);
      const expected = Erlang["binary_to_atom/2"](binary, encoding);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first argument is not valid UTF-8", () => {
      const invalidBytes = [
        [0xff],
        [0xc0, 0x80],
        [0xed, 0xa0, 0x80],
        [0x61, 0xc3],
      ];

      for (const bytes of invalidBytes) {
        assertBoxedError(
          () => binary_to_existing_atom(Bitstring.fromBytes(bytes), encoding),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid UTF8 encoding"),
        );
      }
    });

    it("error frame carries args and error_info", () => {
      const binary = Bitstring.fromBytes([0xff]);
      let caught;

      try {
        binary_to_existing_atom(binary, encoding);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "binary_to_existing_atom",
          Type.list([binary, encoding]),
        ),
      ]);
    });
  });

  describe("binary_to_float/1", () => {
    const binary_to_float = Erlang["binary_to_float/1"];

    it("positive float without sign in decimal notation", () => {
      const input = Type.bitstring("1.23");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(1.23));
    });

    it("positive float with sign in decimal notation", () => {
      const input = Type.bitstring("+1.23");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(1.23));
    });

    it("negative float in decimal notation", () => {
      const input = Type.bitstring("-1.23");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(-1.23));
    });

    it("unsigned zero float in decimal notation", () => {
      const input = Type.bitstring("0.0");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("signed positive zero float in decimal notation", () => {
      const input = Type.bitstring("+0.0");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("signed negative zero float in decimal notation", () => {
      const input = Type.bitstring("-0.0");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("positive float in scientific notation", () => {
      const input = Type.bitstring("1.23456e+3");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(1234.56));
    });

    it("negative float in scientific notation", () => {
      const input = Type.bitstring("-1.23456e+3");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(-1234.56));
    });

    it("unsigned zero float in scientific notation", () => {
      const input = Type.bitstring("0.0e+1");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("signed positive zero float in scientific notation", () => {
      const input = Type.bitstring("+0.0e+1");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("signed negative zero float in scientific notation", () => {
      const input = Type.bitstring("-0.0e+1");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("positive integer", () => {
      const input = Type.bitstring("123");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("negative integer", () => {
      const input = Type.bitstring("-123");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("zero integer", () => {
      const input = Type.bitstring("0");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with leading zeros", () => {
      const input = Type.bitstring("00012.34");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(12.34));
    });

    it("uppercase scientific notation", () => {
      const input = Type.bitstring("1.23456E3");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(1234.56));
    });

    it("negative exponent", () => {
      const input = Type.bitstring("1.23e-3");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(0.00123));
    });

    it("non-binary bitstring input", () => {
      const input = Bitstring.fromBits([1, 0, 1]);

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("non-bitstring input", () => {
      const input = Type.atom("abc");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("with underscore", () => {
      const input = Type.bitstring("1_000.5");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("invalid float format", () => {
      const input = Type.bitstring("12.3.4");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("non-numeric text", () => {
      const input = Type.bitstring("abc");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("empty input", () => {
      const input = Type.bitstring("");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("decimal point only", () => {
      const input = Type.bitstring(".");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with leading dot", () => {
      const input = Type.bitstring(".5");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing dot", () => {
      const input = Type.bitstring("5.");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("scientific notation without the fractional part", () => {
      const input = Type.bitstring("3e10");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing exponent marker", () => {
      const input = Type.bitstring("2e");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with leading whitespace", () => {
      const input = Type.bitstring(" 12.3");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing whitespace", () => {
      const input = Type.bitstring("12.3 ");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with multiple exponent markers", () => {
      const input = Type.bitstring("1e2e3");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("Infinity text", () => {
      const input = Type.bitstring("Infinity");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("hex-style JS float", () => {
      const input = Type.bitstring("0x1.fp2");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("positive text above the max float", () => {
      const input = Type.bitstring("1.0e400");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("negative text above the max float", () => {
      const input = Type.bitstring("-1.0e400");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("float that rounds past the max float", () => {
      const input = Type.bitstring("1.7976931348623159e308");

      assertBoxedError(
        () => binary_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    // Boundary check, passes without the overflow fix: the text just below overflow gives the max float.
    it("float that rounds to the max float", () => {
      const input = Type.bitstring("1.7976931348623158e308");
      const result = binary_to_float(input);

      assert.deepStrictEqual(result, Type.float(1.7976931348623157e308));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["binary_to_float/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("binary_to_float", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("binary_to_list/1", () => {
    const binary_to_list = Erlang["binary_to_list/1"];

    it("converts a bytes-based binary to a list of integers", () => {
      const binary = Bitstring.fromBytes([1, 2, 3]);
      const result = binary_to_list(binary);

      const expected = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts a text-based binary to a list of integers", () => {
      const binary = Type.bitstring("abc");
      const result = binary_to_list(binary);

      const expected = Type.list([
        Type.integer(97),
        Type.integer(98),
        Type.integer(99),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("converts an empty bytes-based binary to an empty list", () => {
      const binary = Bitstring.fromBytes([]);

      const result = binary_to_list(binary);
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });

    it("converts an empty text-based binary to an empty list", () => {
      const binary = Type.bitstring("");
      const result = binary_to_list(binary);
      const expected = Type.list();

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a bitstring", () => {
      assertBoxedError(
        () => binary_to_list(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => binary_to_list(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["binary_to_list/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("binary_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("binary_to_term/1", () => {
    const binary_to_term = Erlang["binary_to_term/1"];

    // LOCAL_EXT, the hash of the term's bytes, then the term's bytes.
    const local = (termBytes, hashOffset = 0) => {
      const hash =
        Erlang["_local_term_hash/1"](Uint8Array.from(termBytes)) + hashOffset;

      return [
        121,
        ...[24, 16, 8, 0].map((shift) => (hash >>> shift) & 255),
        ...termBytes,
      ];
    };

    describe("integers", () => {
      it("decodes small positive integer (SMALL_INTEGER_EXT)", () => {
        // :erlang.term_to_binary(42) = <<131, 97, 42>>
        const binary = Bitstring.fromBytes([131, 97, 42]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(42));
      });

      it("decodes small positive integer (max value 255)", () => {
        // :erlang.term_to_binary(255) = <<131, 97, 255>>
        const binary = Bitstring.fromBytes([131, 97, 255]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(255));
      });

      it("decodes positive integer (INTEGER_EXT)", () => {
        // :erlang.term_to_binary(1000) = <<131, 98, 0, 0, 3, 232>>
        const binary = Bitstring.fromBytes([131, 98, 0, 0, 3, 232]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(1000));
      });

      it("decodes negative integer (INTEGER_EXT)", () => {
        // :erlang.term_to_binary(-100) = <<131, 98, 255, 255, 255, 156>>
        const binary = Bitstring.fromBytes([131, 98, 255, 255, 255, 156]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(-100));
      });

      it("decodes INTEGER_EXT at int32 max boundary (2^31 - 1)", () => {
        // :erlang.term_to_binary(2147483647) = <<131, 98, 127, 255, 255, 255>>
        const binary = Bitstring.fromBytes([131, 98, 127, 255, 255, 255]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(2147483647));
      });

      it("decodes INTEGER_EXT at int32 min boundary (-2^31)", () => {
        // :erlang.term_to_binary(-2147483648) = <<131, 98, 128, 0, 0, 0>>
        const binary = Bitstring.fromBytes([131, 98, 128, 0, 0, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(-2147483648));
      });

      it("decodes large positive integer (SMALL_BIG_EXT)", () => {
        // :erlang.term_to_binary(1000000000000) = <<131, 110, 5, 0, 0, 16, 165, 212, 232>>
        const binary = Bitstring.fromBytes([
          131, 110, 5, 0, 0, 16, 165, 212, 232,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(1000000000000n));
      });

      it("decodes large negative integer (SMALL_BIG_EXT)", () => {
        // :erlang.term_to_binary(-1000000000000) = <<131, 110, 5, 1, 0, 16, 165, 212, 232>>
        const binary = Bitstring.fromBytes([
          131, 110, 5, 1, 0, 16, 165, 212, 232,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(-1000000000000n));
      });

      it("decodes large positive integer (LARGE_BIG_EXT)", () => {
        // 2^2048 requires 257 bytes (bit 2048 is in byte 256), which requires LARGE_BIG_EXT (SMALL_BIG_EXT max is 255 bytes)
        // Format: [131, 111, length(4 bytes BE), sign(1 byte), data bytes(LE)]
        const bytes = new Uint8Array(1 + 1 + 4 + 1 + 257);
        bytes[0] = 131;
        bytes[1] = 111;
        bytes[2] = 0; // Length: 257 (0x00000101 in big-endian)
        bytes[3] = 0;
        bytes[4] = 1;
        bytes[5] = 1;
        bytes[6] = 0; // Sign: 0 (positive)
        // 2^2048 in little-endian: byte 256 (index 7+256=263) has bit 0 set (0x01), all others are 0x00
        bytes[263] = 1; // byte at index 7 + 256 = 263

        const binary = Bitstring.fromBytes(bytes);
        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(2n ** 2048n));
      });

      it("decodes LARGE_BIG_EXT with the most digit bytes the BEAM takes", () => {
        // 524280 bytes (0x0007fff8)
        const bytes = new Uint8Array(7 + 524_280).fill(0xff);
        bytes.set([131, 111, 0, 7, 0xff, 0xf8, 1]);

        const result = binary_to_term(Bitstring.fromBytes(bytes));

        // isTrue keeps the huge integer out of the failure message.
        assert.isTrue(Type.integerToBigInt(result) === 1n - (1n << 4_194_240n));
      });

      it("raises ArgumentError for LARGE_BIG_EXT with more digit bytes than the BEAM takes", () => {
        // 524281 bytes (0x0007fff9), all zeros
        const bytes = new Uint8Array(7 + 524_281);
        bytes.set([131, 111, 0, 7, 0xff, 0xf9, 0]);

        const binary = Bitstring.fromBytes(bytes);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for INTEGER_EXT boundary - value truncated", () => {
        // INTEGER_EXT (98) but only 2 bytes instead of 4
        const binary = Bitstring.fromBytes([131, 98, 0, 0]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for malformed SMALL_BIG_EXT with n exceeding data", () => {
        // SMALL_BIG_EXT (110) with n=100 but insufficient bytes
        const binary = Bitstring.fromBytes([131, 110, 100, 0, 1, 2, 3]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for malformed LARGE_BIG_EXT with n exceeding data", () => {
        // LARGE_BIG_EXT (111) with large n but insufficient bytes
        const binary = Bitstring.fromBytes([131, 111, 0, 0, 1, 0, 0, 1, 2, 3]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes SMALL_BIG_EXT with non-{0,1} sign byte as negative", () => {
        // OTP treats any non-zero Sign byte as negative, not only 1.
        // SMALL_BIG_EXT (110), n=1, sign=2, value byte 42 -> -42.
        const binary = Bitstring.fromBytes([131, 110, 1, 2, 42]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(-42));
      });

      it("decodes LARGE_BIG_EXT with non-{0,1} sign byte as negative", () => {
        // OTP treats any non-zero Sign byte as negative.
        // LARGE_BIG_EXT (111), n=1, sign=255, value byte 42 -> -42.
        const binary = Bitstring.fromBytes([131, 111, 0, 0, 0, 1, 255, 42]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(-42));
      });
    });

    describe("atoms", () => {
      it("decodes UTF-8 atom (ATOM_UTF8_EXT)", () => {
        // élixir as UTF-8 atom using ATOM_UTF8_EXT (tag 118)
        const name = "élixir";

        const nameBytes = new TextEncoder().encode(name);

        // ATOM_UTF8_EXT uses 16-bit big-endian length
        const lengthHigh = (nameBytes.length >> 8) & 0xff;
        const lengthLow = nameBytes.length & 0xff;

        const binary = Bitstring.fromBytes([
          131,
          118,
          lengthHigh,
          lengthLow,
          ...nameBytes,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom(name));
      });

      it("decodes UTF-8 atom (SMALL_ATOM_UTF8_EXT)", () => {
        // :erlang.term_to_binary(:test) = <<131, 119, 4, 116, 101, 115, 116>>
        const binary = Bitstring.fromBytes([131, 119, 4, 116, 101, 115, 116]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom("test"));
      });

      it("keeps a leading byte order mark in a UTF-8 atom", () => {
        // SMALL_ATOM_UTF8_EXT (tag 119) with the name <<0xEF, 0xBB, 0xBF, "a">>
        const binary = Bitstring.fromBytes([131, 119, 4, 0xef, 0xbb, 0xbf, 97]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom("\uFEFFa"));
      });

      it("decodes atom (ATOM_EXT)", () => {
        // elixir as Latin-1 atom using ATOM_EXT (tag 100)
        const name = "elixir";

        const nameBytes = new TextEncoder().encode(name);

        // ATOM_EXT uses 16-bit big-endian length
        const lengthHigh = (nameBytes.length >> 8) & 0xff;
        const lengthLow = nameBytes.length & 0xff;

        const binary = Bitstring.fromBytes([
          131,
          100,
          lengthHigh,
          lengthLow,
          ...nameBytes,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom(name));
      });

      it("decodes small atom (SMALL_ATOM_EXT)", () => {
        // elixir as Latin-1 atom using SMALL_ATOM_EXT (tag 115)
        const name = "elixir";

        const nameBytes = new TextEncoder().encode(name);

        const binary = Bitstring.fromBytes([
          131,
          115,
          nameBytes.length,
          ...nameBytes,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom(name));
      });

      it("decodes longer atom", () => {
        // :erlang.term_to_binary(:test_atom) = <<131, 119, 9, 116, 101, 115, 116, 95, 97, 116, 111, 109>>
        const binary = Bitstring.fromBytes([
          131, 119, 9, 116, 101, 115, 116, 95, 97, 116, 111, 109,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom("test_atom"));
      });

      it("decodes true atom", () => {
        // :erlang.term_to_binary(true) = <<131, 119, 4, 116, 114, 117, 101>>
        const binary = Bitstring.fromBytes([131, 119, 4, 116, 114, 117, 101]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom("true"));
      });

      it("decodes false atom", () => {
        // :erlang.term_to_binary(false) = <<131, 119, 5, 102, 97, 108, 115, 101>>
        const binary = Bitstring.fromBytes([
          131, 119, 5, 102, 97, 108, 115, 101,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom("false"));
      });

      it("ATOM_EXT format with Latin-1 atoms", () => {
        // ATOM_EXT (tag 100) with various atom names
        const testAtoms = [
          "test",
          "hello_world",
          "a",
          "", // empty atom
          "special-atom!@#",
          "atom_with_underscores_123",
        ];

        for (const name of testAtoms) {
          const nameBytes = new TextEncoder().encode(name);
          const lengthHigh = (nameBytes.length >> 8) & 0xff;
          const lengthLow = nameBytes.length & 0xff;

          const binary = Bitstring.fromBytes([
            131,
            100,
            lengthHigh,
            lengthLow,
            ...nameBytes,
          ]);

          const result = binary_to_term(binary);

          assertBoxedStrictEqual(result, Type.atom(name));
        }
      });

      it("SMALL_ATOM_UTF8_EXT format with UTF-8 atoms", () => {
        // SMALL_ATOM_UTF8_EXT (tag 119) with multi-byte UTF-8 characters.
        // Exercises ERTS.utf8Decoder paths that the ASCII-only tests cannot.
        const testAtoms = [
          "élixir", // 2-byte UTF-8 chars
          "café",
          "测试", // 3-byte UTF-8 chars
          "🚀", // 4-byte UTF-8 char
          "ñoño",
        ];

        for (const name of testAtoms) {
          const nameBytes = new TextEncoder().encode(name);

          const binary = Bitstring.fromBytes([
            131,
            119,
            nameBytes.length,
            ...nameBytes,
          ]);

          const result = binary_to_term(binary);

          assertBoxedStrictEqual(result, Type.atom(name));
        }
      });

      it("raises ArgumentError for malformed ATOM_EXT with length exceeding data", () => {
        // ATOM_EXT (100) with length 100 but only 2 bytes
        const binary = Bitstring.fromBytes([131, 100, 0, 100, 65, 66]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for malformed SMALL_ATOM_UTF8_EXT with length exceeding data", () => {
        // SMALL_ATOM_UTF8_EXT (119) with length 50 but only 2 bytes
        const binary = Bitstring.fromBytes([131, 119, 50, 65, 66]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for ATOM_UTF8_EXT with invalid UTF-8 bytes", () => {
        // ATOM_UTF8_EXT (118) with length 2 and invalid UTF-8 sequence (0xC3 0x28)
        const binary = Bitstring.fromBytes([131, 118, 0, 2, 0xc3, 0x28]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for SMALL_ATOM_UTF8_EXT with invalid UTF-8 bytes", () => {
        // SMALL_ATOM_UTF8_EXT (119) with length 2 and invalid UTF-8 sequence (0xC3 0x28)
        const binary = Bitstring.fromBytes([131, 119, 2, 0xc3, 0x28]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for ATOM_EXT with byte length exceeding 255", () => {
        // ATOM_EXT (100) with 256 Latin-1 bytes. OTP caps atom names at 255 chars.
        const len = 256;

        const bytes = new Uint8Array(4 + len);
        bytes[0] = 131;
        bytes[1] = 100;
        bytes[2] = (len >> 8) & 0xff;
        bytes[3] = len & 0xff;
        bytes.fill(0x61, 4); // 'a'

        const binary = Bitstring.fromBytes(bytes);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for ATOM_UTF8_EXT with codepoint count exceeding 255", () => {
        // ATOM_UTF8_EXT (118) with 256 ASCII bytes (256 codepoints). OTP caps
        // UTF-8 atom names at 255 codepoints, not at byte length: 100 emoji
        // (400 bytes, 100 codepoints) is accepted by OTP, but 256 ASCII
        // codepoints is not.
        const len = 256;

        const bytes = new Uint8Array(4 + len);
        bytes[0] = 131;
        bytes[1] = 118;
        bytes[2] = (len >> 8) & 0xff;
        bytes[3] = len & 0xff;
        bytes.fill(0x61, 4); // 'a'

        const binary = Bitstring.fromBytes(bytes);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes ATOM_UTF8_EXT with 255 multibyte codepoints (>255 bytes)", () => {
        // 255 rocket emoji (4 bytes each = 1020 bytes). Exercises the
        // codepoint-vs-byte distinction: byte length > 255 is allowed when
        // codepoint count <= 255.
        const name = "🚀".repeat(255);
        const nameBytes = new TextEncoder().encode(name);
        const lengthHigh = (nameBytes.length >> 8) & 0xff;
        const lengthLow = nameBytes.length & 0xff;

        const binary = Bitstring.fromBytes([
          131,
          118,
          lengthHigh,
          lengthLow,
          ...nameBytes,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.atom(name));
      });
    });

    describe("binaries", () => {
      it("decodes binary string (BINARY_EXT)", () => {
        // :erlang.term_to_binary("hello") = <<131, 109, 0, 0, 0, 5, 104, 101, 108, 108, 111>>
        const binary = Bitstring.fromBytes([
          131, 109, 0, 0, 0, 5, 104, 101, 108, 108, 111,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.bitstring("hello"));
      });

      it("decodes empty binary", () => {
        // :erlang.term_to_binary("") = <<131, 109, 0, 0, 0, 0>>
        const binary = Bitstring.fromBytes([131, 109, 0, 0, 0, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.bitstring(""));
      });

      it("BINARY_EXT format with various binary data", () => {
        // BINARY_EXT (tag 109) with different binary content
        const testCases = [
          new Uint8Array(0),
          new TextEncoder().encode("hello"),
          new TextEncoder().encode("world with spaces"),
          new TextEncoder().encode("binary\0with\0nulls"),
          new TextEncoder().encode("UTF-8: élixir café 测试 🚀"),
          new Uint8Array([0, 1, 2, 255, 254, 253]),
          new TextEncoder().encode("x".repeat(1000)),
        ];

        for (const content of testCases) {
          const len = content.length;

          const fullBytes = new Uint8Array(6 + len);
          fullBytes[0] = 131;
          fullBytes[1] = 109;
          fullBytes[2] = (len >> 24) & 0xff;
          fullBytes[3] = (len >> 16) & 0xff;
          fullBytes[4] = (len >> 8) & 0xff;
          fullBytes[5] = len & 0xff;
          fullBytes.set(content, 6);

          const binary = Bitstring.fromBytes(fullBytes);
          const result = binary_to_term(binary);

          assertBoxedStrictEqual(result, Bitstring.fromBytes(content));
        }
      });

      it("raises ArgumentError for malformed BINARY_EXT with length exceeding data", () => {
        // BINARY_EXT (109) with length 10 but only 2 bytes of data
        const binary = Bitstring.fromBytes([131, 109, 0, 0, 0, 10, 65, 66]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("tuples", () => {
      it("decodes small tuple (SMALL_TUPLE_EXT)", () => {
        // :erlang.term_to_binary({1, 2, 3}) = <<131, 104, 3, 97, 1, 97, 2, 97, 3>>
        const binary = Bitstring.fromBytes([131, 104, 3, 97, 1, 97, 2, 97, 3]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(1), Type.integer(2), Type.integer(3)]),
        );
      });

      it("decodes large tuple (LARGE_TUPLE_EXT)", () => {
        // Create a tuple with 300 elements using LARGE_TUPLE_EXT (tag 105)
        const arity = 300;

        // Header: version (131) + LARGE_TUPLE_EXT tag (105) + arity as 32-bit big-endian

        const arityBytes = [
          (arity >> 24) & 0xff,
          (arity >> 16) & 0xff,
          (arity >> 8) & 0xff,
          arity & 0xff,
        ];

        const header = new Uint8Array([131, 105, ...arityBytes]);

        // Create element bytes: use SMALL_INTEGER_EXT (tag 97) for values <=255,
        // INTEGER_EXT (tag 98) for values >255
        const elementBytes = [];
        for (let i = 1; i <= arity; i++) {
          if (i <= 255) {
            elementBytes.push(97, i); // SMALL_INTEGER_EXT + value
          } else {
            // INTEGER_EXT (tag 98) + 4 bytes big-endian signed integer
            elementBytes.push(
              98,
              (i >> 24) & 0xff,
              (i >> 16) & 0xff,
              (i >> 8) & 0xff,
              i & 0xff,
            );
          }
        }

        const binary = Bitstring.fromBytes([...header, ...elementBytes]);
        const result = binary_to_term(binary);

        assert.strictEqual(Type.isTuple(result), true);
        assert.strictEqual(Type.tupleSize(result), arity);
        assertBoxedStrictEqual(Type.tupleGet(result, 0), Type.integer(1));
        assertBoxedStrictEqual(Type.tupleGet(result, 255), Type.integer(256)); // Verify no wraparound
        assertBoxedStrictEqual(Type.tupleGet(result, 299), Type.integer(300)); // Verify last element
      });

      it("decodes empty tuple", () => {
        // :erlang.term_to_binary({}) = <<131, 104, 0>>
        const binary = Bitstring.fromBytes([131, 104, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.tuple([]));
      });

      it("decodes nested tuple", () => {
        // :erlang.term_to_binary({1, {2, 3}}) = <<131, 104, 2, 97, 1, 104, 2, 97, 2, 97, 3>>
        const binary = Bitstring.fromBytes([
          131, 104, 2, 97, 1, 104, 2, 97, 2, 97, 3,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.integer(1),
            Type.tuple([Type.integer(2), Type.integer(3)]),
          ]),
        );
      });

      it("raises ArgumentError for malformed SMALL_TUPLE_EXT with arity exceeding available data", () => {
        // SMALL_TUPLE_EXT (104) with arity 5 but only 1 element
        const binary = Bitstring.fromBytes([131, 104, 5, 97, 1]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for nested term truncation", () => {
        // SMALL_TUPLE_EXT with 2 elements, but second element is truncated
        // [131, 104, 2, 97, 1, 97] - missing last byte
        const binary = Bitstring.fromBytes([131, 104, 2, 97, 1, 97]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for LARGE_TUPLE_EXT with zero arity but missing NIL_EXT", () => {
        // LARGE_TUPLE_EXT (105) with arity 0 - should work, but let's test malformed version
        const binary = Bitstring.fromBytes([131, 105, 0, 0, 0, 1]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("lists", () => {
      it("decodes empty list (NIL_EXT)", () => {
        // :erlang.term_to_binary([]) = <<131, 106>>
        const binary = Bitstring.fromBytes([131, 106]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.list([]));
      });

      it("decodes string list (STRING_EXT)", () => {
        // :erlang.term_to_binary([1, 2, 3]) = <<131, 107, 0, 3, 1, 2, 3>>
        const binary = Bitstring.fromBytes([131, 107, 0, 3, 1, 2, 3]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        );
      });

      it("decodes proper list (LIST_EXT)", () => {
        // :erlang.term_to_binary([100, 200, 300]) = <<131, 108, 0, 0, 0, 3, 97, 100, 98, 0, 0, 0, 200, 98, 0, 0, 1, 44, 106>>
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 3, 97, 100, 98, 0, 0, 0, 200, 98, 0, 0, 1, 44, 106,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(100), Type.integer(200), Type.integer(300)]),
        );
      });

      it("decodes improper list (LIST_EXT)", () => {
        // :erlang.term_to_binary([1 | [2 | [3 | 4]]]) - improper list
        // The tail is 4 instead of empty list (NIL_EXT)
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 3, 97, 1, 97, 2, 97, 3, 97, 4,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
            Type.integer(4),
          ]),
        );
      });

      it("decodes LIST_EXT with proper list tail (LIST_EXT)", () => {
        // LIST_EXT (108) [1 | tail] with tail = LIST_EXT [2]
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 1, 97, 1, 108, 0, 0, 0, 1, 97, 2, 106,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(1), Type.integer(2)]),
        );
      });

      it("decodes LIST_EXT with proper list tail (STRING_EXT)", () => {
        // LIST_EXT (108) [1 | tail] with tail = STRING_EXT [2, 3]
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 1, 97, 1, 107, 0, 2, 2, 3,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
        );
      });

      it("decodes LIST_EXT with improper list tail", () => {
        // LIST_EXT (108) [1 | tail] with tail = LIST_EXT [2 | 3]
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 1, 97, 1, 108, 0, 0, 0, 1, 97, 2, 97, 3,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.improperList([
            Type.integer(1),
            Type.integer(2),
            Type.integer(3),
          ]),
        );
      });

      it("decodes LIST_EXT with length 0 and non-list tail to the tail term", () => {
        // LIST_EXT (108) with length 0 and SMALL_INTEGER_EXT (97) 1 as tail
        // OTP collapses this to the integer 1.
        const binary = Bitstring.fromBytes([131, 108, 0, 0, 0, 0, 97, 1]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(1));
      });

      it("decodes LIST_EXT with length 0 and NIL_EXT tail to empty list", () => {
        // LIST_EXT (108) with length 0 and NIL_EXT (106) tail
        const binary = Bitstring.fromBytes([131, 108, 0, 0, 0, 0, 106]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.list([]));
      });

      it("decodes LIST_EXT with length 0 and improper-list tail to the tail term", () => {
        // LIST_EXT (108) with length 0 and tail = LIST_EXT [1 | 2]
        // OTP collapses this to the improper list [1 | 2].
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 0, 108, 0, 0, 0, 1, 97, 1, 97, 2,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.improperList([Type.integer(1), Type.integer(2)]),
        );
      });

      it("raises ArgumentError for malformed STRING_EXT with length exceeding data", () => {
        // STRING_EXT (107) with length 100 but only 2 bytes of data
        const binary = Bitstring.fromBytes([131, 107, 0, 100, 65, 66]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for malformed LIST_EXT with length exceeding data", () => {
        // LIST_EXT (108) with length 10 but no elements
        const binary = Bitstring.fromBytes([131, 108, 0, 0, 0, 10]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("maps", () => {
      it("decodes empty map", () => {
        // :erlang.term_to_binary(%{}) = <<131, 116, 0, 0, 0, 0>>
        const binary = Bitstring.fromBytes([131, 116, 0, 0, 0, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.map([]));
      });

      it("decodes maps and tuples that hold empty ones among other items", () => {
        // :erlang.term_to_binary({%{}, {}, %{1 => {}, %{} => [{}, %{} | {}]}, 2})
        const binary = Bitstring.fromBytes([
          131, 104, 4, 116, 0, 0, 0, 0, 104, 0, 116, 0, 0, 0, 2, 97, 1, 104, 0,
          116, 0, 0, 0, 0, 108, 0, 0, 0, 2, 104, 0, 116, 0, 0, 0, 0, 104, 0, 97,
          2,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.map(),
            Type.tuple(),
            Type.map([
              [Type.integer(1), Type.tuple()],
              [
                Type.map(),
                Type.improperList([Type.tuple(), Type.map(), Type.tuple()]),
              ],
            ]),
            Type.integer(2),
          ]),
        );
      });

      it("decodes map with atom keys", () => {
        // :erlang.term_to_binary(%{a: 1, b: 2}) = <<131, 116, 0, 0, 0, 2, 119, 1, 97, 97, 1, 119, 1, 98, 97, 2>>
        const binary = Bitstring.fromBytes([
          131, 116, 0, 0, 0, 2, 119, 1, 97, 97, 1, 119, 1, 98, 97, 2,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.map([
            [Type.atom("a"), Type.integer(1)],
            [Type.atom("b"), Type.integer(2)],
          ]),
        );
      });

      it("raises ArgumentError for malformed MAP_EXT with arity exceeding data", () => {
        // MAP_EXT (116) with arity 10 but no key-value pairs
        const binary = Bitstring.fromBytes([131, 116, 0, 0, 0, 10]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for MAP_EXT with duplicate keys", () => {
        // MAP_EXT (116) arity=2, key1=:a value=1, key2=:a value=2 (duplicate).
        // OTP rejects MAP_EXT with non-unique keys.
        const binary = Bitstring.fromBytes([
          131, 116, 0, 0, 0, 2, 100, 0, 1, 97, 97, 1, 100, 0, 1, 97, 97, 2,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes a map holding both 0.0 and -0.0 keys", () => {
        // :erlang.term_to_binary(%{0.0 => 1, -0.0 => 2})
        const binary = Bitstring.fromBytes([
          131, 116, 0, 0, 0, 2, 70, 128, 0, 0, 0, 0, 0, 0, 0, 97, 2, 70, 0, 0,
          0, 0, 0, 0, 0, 0, 97, 1,
        ]);

        const result = binary_to_term(binary);

        assert.equal(Type.mapSize(result), 2);

        assertBoxedStrictEqual(
          Type.mapGet(result, Type.float(0.0)),
          Type.integer(1),
        );

        assertBoxedStrictEqual(
          Type.mapGet(result, Type.float(-0.0)),
          Type.integer(2),
        );
      });

      it('decodes a map holding both {:a, :b} and {:"a),atom(b"} keys', () => {
        // :erlang.term_to_binary(%{{:a, :b} => 1, {:"a),atom(b"} => 2})
        const binary = Bitstring.fromBytes([
          131, 116, 0, 0, 0, 2, 104, 1, 119, 9, 97, 41, 44, 97, 116, 111, 109,
          40, 98, 97, 2, 104, 2, 119, 1, 97, 119, 1, 98, 97, 1,
        ]);

        const result = binary_to_term(binary);

        assert.equal(Type.mapSize(result), 2);

        assertBoxedStrictEqual(
          Type.mapGet(result, Type.tuple([Type.atom("a"), Type.atom("b")])),
          Type.integer(1),
        );

        assertBoxedStrictEqual(
          Type.mapGet(result, Type.tuple([Type.atom("a),atom(b")])),
          Type.integer(2),
        );
      });
    });

    describe("floats", () => {
      it("decodes NEW_FLOAT_EXT (IEEE 754 double)", () => {
        // :erlang.term_to_binary(3.14159) with NEW_FLOAT_EXT tag
        const binary = Bitstring.fromBytes([
          131, 70, 64, 9, 33, 249, 240, 27, 134, 110,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.float(3.14159));
      });

      it("decodes NEW_FLOAT_EXT for negative float", () => {
        // :erlang.term_to_binary(-2.5)
        const binary = Bitstring.fromBytes([131, 70, 192, 4, 0, 0, 0, 0, 0, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.float(-2.5));
      });

      it("decodes NEW_FLOAT_EXT for zero", () => {
        // :erlang.term_to_binary(0.0)
        const binary = Bitstring.fromBytes([131, 70, 0, 0, 0, 0, 0, 0, 0, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.float(0.0));
      });

      it("decodes FLOAT_EXT (deprecated string format)", () => {
        // FLOAT_EXT: tag 99, followed by 31 bytes (null-terminated string).
        // Encoding 1.5 as "1.50000000000000000000e+00" (31 bytes with null padding).
        const floatStr = "1.50000000000000000000e+00";

        const bytes = new Uint8Array(33);
        bytes[0] = 131; // ETF version
        bytes[1] = 99; // FLOAT_EXT tag
        for (let i = 0; i < floatStr.length; i++) {
          bytes[2 + i] = floatStr.charCodeAt(i);
        }

        // Remaining bytes are 0 (null padding)
        const binary = Bitstring.fromBytes(bytes);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.float(1.5));
      });

      describe("FLOAT_EXT text", () => {
        const decodeText = (text) => {
          const bytes = new Uint8Array(33);
          bytes[0] = 131;
          bytes[1] = 99;

          for (let i = 0; i < text.length; i++) {
            bytes[2 + i] = text.charCodeAt(i);
          }

          return binary_to_term(Bitstring.fromBytes(bytes));
        };

        it("accepts 1.5", () => {
          assertBoxedStrictEqual(decodeText("1.5"), Type.float(1.5));
        });

        it("accepts 1.50000000000000000000e+00", () => {
          assertBoxedStrictEqual(
            decodeText("1.50000000000000000000e+00"),
            Type.float(1.5),
          );
        });

        it("accepts -0.0", () => {
          assertBoxedStrictEqual(decodeText("-0.0"), Type.float(-0.0));
        });

        it("accepts 1.0e5", () => {
          assertBoxedStrictEqual(decodeText("1.0e5"), Type.float(100000.0));
        });

        it("accepts +1.5", () => {
          assertBoxedStrictEqual(decodeText("+1.5"), Type.float(1.5));
        });

        it("accepts 1.5E+00", () => {
          assertBoxedStrictEqual(decodeText("1.5E+00"), Type.float(1.5));
        });

        it("accepts 01.5", () => {
          assertBoxedStrictEqual(decodeText("01.5"), Type.float(1.5));
        });

        it("ignores everything after the first NUL", () => {
          assertBoxedStrictEqual(decodeText("1.5\0\nabc"), Type.float(1.5));
        });

        it("accepts a NUL in the last byte", () => {
          assertBoxedStrictEqual(
            decodeText("1.5" + "0".repeat(27) + "\0"),
            Type.float(1.5),
          );
        });

        it("refuses text with no NUL", () => {
          assertBoxedError(
            () => decodeText("1.5" + "0".repeat(28)),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1"', () => {
          assertBoxedError(
            () => decodeText("1"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses " 1.5"', () => {
          assertBoxedError(
            () => decodeText(" 1.5"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1.5x"', () => {
          assertBoxedError(
            () => decodeText("1.5x"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1.5e"', () => {
          assertBoxedError(
            () => decodeText("1.5e"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses ".5"', () => {
          assertBoxedError(
            () => decodeText(".5"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "0x10"', () => {
          assertBoxedError(
            () => decodeText("0x10"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1.5   "', () => {
          assertBoxedError(
            () => decodeText("1.5   "),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1_0.0"', () => {
          assertBoxedError(
            () => decodeText("1_0.0"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1e5"', () => {
          assertBoxedError(
            () => decodeText("1e5"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "inf"', () => {
          assertBoxedError(
            () => decodeText("inf"),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it('refuses "1."', () => {
          assertBoxedError(
            () => decodeText("1."),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        });

        it("ignores what follows the NUL", () => {
          assertBoxedStrictEqual(decodeText("1.5\0xyz"), Type.float(1.5));
        });
      });

      it("raises ArgumentError for FLOAT_EXT with truncated data", () => {
        // Only 10 bytes after tag instead of 31
        const bytes = new Uint8Array([
          131, 99, 49, 46, 50, 51, 0, 0, 0, 0, 0, 0,
        ]);

        const binary = Bitstring.fromBytes(bytes);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEW_FLOAT_EXT truncated", () => {
        // NEW_FLOAT_EXT (70) but only 4 bytes instead of 8
        const binary = Bitstring.fromBytes([131, 70, 0, 0, 0, 0]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEW_FLOAT_EXT with NaN bit pattern", () => {
        // NEW_FLOAT_EXT (70) followed by IEEE 754 quiet NaN bytes.
        // OTP rejects non-finite floats.
        const binary = Bitstring.fromBytes([
          131, 70, 127, 248, 0, 0, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEW_FLOAT_EXT with +Infinity bit pattern", () => {
        // NEW_FLOAT_EXT (70) followed by IEEE 754 +Infinity bytes.
        const binary = Bitstring.fromBytes([
          131, 70, 127, 240, 0, 0, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEW_FLOAT_EXT with -Infinity bit pattern", () => {
        // NEW_FLOAT_EXT (70) followed by IEEE 754 -Infinity bytes.
        const binary = Bitstring.fromBytes([
          131, 70, 255, 240, 0, 0, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for FLOAT_EXT with Infinity string", () => {
        // FLOAT_EXT (99) with the string "Infinity" - parseFloat returns
        // Infinity, but OTP rejects non-finite floats.
        const floatStr = "Infinity";

        const bytes = new Uint8Array(33);
        bytes[0] = 131;
        bytes[1] = 99;
        for (let i = 0; i < floatStr.length; i++) {
          bytes[2 + i] = floatStr.charCodeAt(i);
        }

        const binary = Bitstring.fromBytes(bytes);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("bitstrings", () => {
      it("decodes BIT_BINARY_EXT with partial byte", () => {
        // Bitstring with 5 bits: <<1::5>>
        // 131 - VERSION_NUMBER
        // 77 - BIT_BINARY_EXT
        // 0, 0, 0, 1 - length (1 byte)
        // 5 - bits in last byte
        // 0b00001000 (8) - the byte with 5 bits set (bit pattern 00001)
        const binary = Bitstring.fromBytes([131, 77, 0, 0, 0, 1, 5, 8]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Bitstring.fromBits([0, 0, 0, 0, 1]));
      });

      it("decodes BIT_BINARY_EXT with full bytes (Bits=8)", () => {
        // BIT_BINARY_EXT with 2 bytes, 8 bits used in last byte
        // 131 - VERSION_MAGIC
        // 77 - BIT_BINARY_EXT
        // 0, 0, 0, 2 - length (2 bytes)
        // 8 - bits used in last byte (8 = full byte)
        // 255, 0 - the actual data bytes
        const binary = Bitstring.fromBytes([131, 77, 0, 0, 0, 2, 8, 255, 0]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Bitstring.fromBytes([255, 0]));
      });

      it("raises ArgumentError for malformed BIT_BINARY_EXT with length exceeding data", () => {
        // BIT_BINARY_EXT (77) with length 100 but only 2 bytes
        const binary = Bitstring.fromBytes([131, 77, 0, 0, 0, 100, 5, 65, 66]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for BIT_BINARY_EXT with Bits=0", () => {
        // BIT_BINARY_EXT (77) with length 1, bits 0 (invalid - spec says 1-8).
        // Pins the Bits arm of the guard; the Length=0 test below pins the
        // Length arm. Without this test, removing the `bits < 1 || bits > 8`
        // check would not fail any other existing test.
        const binary = Bitstring.fromBytes([131, 77, 0, 0, 0, 1, 0, 0]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for BIT_BINARY_EXT with Length=0", () => {
        // BIT_BINARY_EXT (77) with length 0, bits 8. OTP rejects: trailing-
        // bits count is meaningless without any data byte.
        const binary = Bitstring.fromBytes([131, 77, 0, 0, 0, 0, 8]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("references", () => {
      it("decodes REFERENCE_EXT", () => {
        // REFERENCE_EXT (deprecated format), node encoded as SMALL_ATOM_UTF8_EXT.
        // 131 - VERSION_NUMBER
        // 101 - REFERENCE_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // 0, 0, 0, 42 - single ID word (32-bit)
        // 1 - creation (8-bit)
        const binary = Bitstring.fromBytes([
          131, 101, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 42, 1,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 1);
        assert.deepStrictEqual(result.idWords, [42]);
      });

      it("decodes REFERENCE_EXT with SMALL_ATOM_EXT", () => {
        // Integration test: SMALL_ATOM_EXT used as the node sub-term.
        // Validates SMALL_ATOM_EXT's newOffset is correctly propagated when the
        // atom is followed by more bytes - the standalone atom test cannot
        // catch a wrong newOffset because the atom is the entire term there.
        // 131 - VERSION_NUMBER
        // 101 - REFERENCE_EXT
        // 115 - SMALL_ATOM_EXT
        // 13 - node name length (8-bit)
        // "nonode@nohost" - node name
        // 0, 0, 1, 200 - single ID word (32-bit)
        // 3 - creation (8-bit)
        const binary = Bitstring.fromBytes([
          131, 101, 115, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 1, 200, 3,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 3);
        assert.deepStrictEqual(result.idWords, [456]);
      });

      it("decodes NEW_REFERENCE_EXT", () => {
        // NEW_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT node
        // 131 - VERSION_NUMBER
        // 114 - NEW_REFERENCE_EXT
        // 0, 3 - number of ID words (3)
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // 0 - creation (1 byte)
        // ID words: 1, 2, 3 (each 4 bytes)
        const binary = Bitstring.fromBytes([
          131, 114, 0, 3, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111,
          104, 111, 115, 116, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 0);
        assert.deepStrictEqual(result.idWords, [1, 2, 3]);
      });

      it("decodes NEW_REFERENCE_EXT with ATOM_EXT", () => {
        // NEW_REFERENCE_EXT with ATOM_EXT node (deprecated format)
        // 131 - VERSION_NUMBER
        // 114 - NEW_REFERENCE_EXT
        // 0, 3 - number of ID words (16-bit big-endian)
        // 100 - ATOM_EXT
        // 0, 13 - node name length (16-bit)
        // "nonode@nohost" - node name
        // 1 - creation (8-bit)
        // 0, 0, 0, 1 - ID word 1 (32-bit)
        // 0, 0, 0, 2 - ID word 2 (32-bit)
        // 0, 0, 0, 3 - ID word 3 (32-bit)
        const binary = Bitstring.fromBytes([
          131, 114, 0, 3, 100, 0, 13, 110, 111, 110, 111, 100, 101, 64, 110,
          111, 104, 111, 115, 116, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 1);
        assert.deepStrictEqual(result.idWords, [1, 2, 3]);
      });

      it("decodes NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT", () => {
        // NEWER_REFERENCE_EXT with SMALL_ATOM_UTF8_EXT node
        // 131 - VERSION_NUMBER
        // 90 - NEWER_REFERENCE_EXT
        // 0, 3 - number of ID words (3)
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // 0, 0, 0, 0 - creation (4 bytes)
        // ID words: 1, 2, 3 (each 4 bytes)
        const binary = Bitstring.fromBytes([
          131, 90, 0, 3, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111,
          104, 111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 0);
        assert.deepStrictEqual(result.idWords, [1, 2, 3]);
      });

      it("decodes NEWER_REFERENCE_EXT with ATOM_EXT", () => {
        // NEWER_REFERENCE_EXT with ATOM_EXT node
        // 131 - VERSION_NUMBER
        // 90 - NEWER_REFERENCE_EXT
        // 0, 3 - number of ID words (3)
        // 100 - ATOM_EXT
        // 0, 13 - node name length (2 bytes)
        // "nonode@nohost" - node name
        // 0, 0, 0, 0 - creation (4 bytes)
        // ID words: 1, 2, 3 (each 4 bytes)
        const binary = Bitstring.fromBytes([
          131, 90, 0, 3, 100, 0, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111,
          104, 111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "reference");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.strictEqual(result.creation, 0);
        assert.deepStrictEqual(result.idWords, [1, 2, 3]);
      });

      it("raises ArgumentError for malformed NEW_REFERENCE_EXT with len exceeding data", () => {
        // NEW_REFERENCE_EXT (114) with len=10 but insufficient id bytes
        const binary = Bitstring.fromBytes([
          131, 114, 0, 10, 119, 4, 110, 111, 100, 101, 0, 0, 0, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEW_REFERENCE_EXT with len exceeding OTP cap of 5", () => {
        // NEW_REFERENCE_EXT (114), Len=6, Node=ATOM "n", Creation=0,
        // ID=6*4 zero bytes (OTP rejects Len > 5).
        const binary = Bitstring.fromBytes([
          131, 114, 0, 6, 100, 0, 1, 110, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
          0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEWER_REFERENCE_EXT with len exceeding OTP cap of 5", () => {
        // NEWER_REFERENCE_EXT (90), Len=6, Node=ATOM "n", Creation=0 (4 bytes),
        // ID=6*4 zero bytes (OTP rejects Len > 5).
        const binary = Bitstring.fromBytes([
          131, 90, 0, 6, 100, 0, 1, 110, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
          0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
      it("raises ArgumentError for NEW_REFERENCE_EXT without ID words", () => {
        // NEW_REFERENCE_EXT (114), Len=0, Node=ATOM "n", Creation=0
        const binary = Bitstring.fromBytes([131, 114, 0, 0, 100, 0, 1, 110, 0]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for NEWER_REFERENCE_EXT without ID words", () => {
        // NEWER_REFERENCE_EXT (90), Len=0, Node=ATOM "n", Creation=0 (4 bytes)
        const binary = Bitstring.fromBytes([
          131, 90, 0, 0, 100, 0, 1, 110, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes the same NEWER_REFERENCE_EXT twice into equal references", () => {
        const binary = Bitstring.fromBytes([
          131, 90, 0, 3, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111,
          104, 111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result1 = binary_to_term(binary);
        const result2 = binary_to_term(binary);

        assert.isTrue(Interpreter.isStrictlyEqual(result1, result2));
      });

      it("decodes NEWER_REFERENCE_EXT into a reference equal to the one the server sends", () => {
        const binary = Bitstring.fromBytes([
          131, 90, 0, 3, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111,
          104, 111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        const result = binary_to_term(binary);
        const expected = Type.reference("nonode@nohost", 0, [1, 2, 3]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("raises ArgumentError for NEWER_REFERENCE_EXT with a non-atom node", () => {
        // NEWER_REFERENCE_EXT (90), Len=1, Node=SMALL_INTEGER_EXT 1 (not an
        // atom), Creation=0 (4 bytes), ID=1
        const binary = Bitstring.fromBytes([
          131, 90, 0, 1, 97, 1, 0, 0, 0, 0, 0, 0, 0, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for a creation over 3 in the old reference formats", () => {
        // REFERENCE_EXT (101) and NEW_REFERENCE_EXT (114) of node n, ID word 7
        for (const bytes of [
          [101, 119, 1, 110, 0, 0, 0, 7, 4],
          [101, 119, 1, 110, 0, 0, 0, 7, 255],
          [114, 0, 1, 119, 1, 110, 4, 0, 0, 0, 7],
          [114, 0, 1, 119, 1, 110, 255, 0, 0, 0, 7],
        ]) {
          assertBoxedError(
            () => binary_to_term(Bitstring.fromBytes([131, ...bytes])),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        }
      });

      it("decodes the largest first ID word of the old formats", () => {
        // ID word 2^18 - 1, Creation=3
        const expected = Type.reference("n", 3, [262143]);

        for (const bytes of [
          [131, 101, 119, 1, 110, 0, 3, 255, 255, 3],
          [131, 114, 0, 1, 119, 1, 110, 3, 0, 3, 255, 255],
        ]) {
          assert.deepStrictEqual(
            binary_to_term(Bitstring.fromBytes(bytes)),
            expected,
          );
        }
      });

      it("raises ArgumentError for a first ID word over 18 bits in the old formats", () => {
        // ID word 2^18, Creation=0
        for (const bytes of [
          [101, 119, 1, 110, 0, 4, 0, 0, 0],
          [114, 0, 1, 119, 1, 110, 0, 0, 4, 0, 0],
        ]) {
          assertBoxedError(
            () => binary_to_term(Bitstring.fromBytes([131, ...bytes])),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        }
      });

      it("gives the node's own references 3 ID words", () => {
        const node = [119, 15, ...Buffer.from(ERTS.nodeTable.CLIENT_NODE)];

        const decode = (creationBytes, idWords) =>
          binary_to_term(
            Bitstring.fromBytes([
              ...[131, 90, 0, idWords.length, ...node, ...creationBytes],
              ...idWords.flatMap((word) => [0, 0, 0, word]),
            ]),
          );

        const ownReference = (idWords) =>
          Type.reference(
            ERTS.nodeTable.CLIENT_NODE,
            ERTS.nodeTable.clientCreation,
            idWords,
          );

        const decodeOwn = (idWords) => decode(clientCreationBytes, idWords);

        assert.deepStrictEqual(decodeOwn([7]), ownReference([7, 0, 0]));
        assert.deepStrictEqual(decodeOwn([7, 8]), ownReference([7, 8, 0]));
        assert.deepStrictEqual(decodeOwn([7, 8, 9]), ownReference([7, 8, 9]));

        assert.deepStrictEqual(
          decodeOwn([7, 8, 9, 10, 11]),
          ownReference([7, 8, 9]),
        );

        // The dropped words are still skipped, here in NEW_REFERENCE_EXT (114). Its creation has 1
        // byte, so it can be the node's own only with the node left out.
        const words = [7, 8, 9, 10, 11].flatMap((word) => [0, 0, 0, word]);

        assert.deepStrictEqual(
          binary_to_term(
            Bitstring.fromBytes([
              131,
              ...local([104, 2, 114, 0, 5, 106, 0, ...words, 97, 1]),
            ]),
          ),
          Type.tuple([ownReference([7, 8, 9]), integer1]),
        );

        // Another creation means another node.
        assert.deepStrictEqual(
          decode([0, 0, 0, 1], [7]),
          Type.reference(ERTS.nodeTable.CLIENT_NODE, 1, [7]),
        );
      });

      it("gives the original object for the reference of an ETS table", () => {
        const ref = ERTS.etsTables.create({
          heir: null,
          isNamed: false,
          keypos: 1,
          name: Type.atom("my_table"),
          protection: "protected",
          type: "set",
        }).id;

        const otherRef = ERTS.uniqueReference();

        try {
          assert.strictEqual(
            binary_to_term(Erlang["term_to_binary/1"](ref)),
            ref,
          );

          ERTS.etsTables.delete(ERTS.etsTables.find(ref, "write"));
          assert.strictEqual(
            binary_to_term(Erlang["term_to_binary/1"](ref)),
            ref,
          );

          const result = binary_to_term(Erlang["term_to_binary/1"](otherRef));
          assert.deepStrictEqual(result, otherRef);
          assert.notStrictEqual(result, otherRef);
        } finally {
          ERTS.etsTables.reset();
        }
      });

      it("decodes a first ID word over 18 bits in NEWER_REFERENCE_EXT", () => {
        const binary = Bitstring.fromBytes([
          131, 90, 0, 1, 119, 1, 110, 0, 0, 0, 1, 0, 4, 0, 0,
        ]);

        assert.deepStrictEqual(
          binary_to_term(binary),
          Type.reference("n", 1, [262144]),
        );
      });
    });

    describe("PIDs", () => {
      it("decodes PID_EXT", () => {
        // PID_EXT format
        // 131 - VERSION_NUMBER
        // 103 - PID_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // ID (4 bytes), Serial (4 bytes), Creation (1 byte)
        const binary = Bitstring.fromBytes([
          131, 103, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 100, 0, 0, 0, 50, 0,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "pid");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.deepStrictEqual(result.segments, [100, 50, 0]);
      });

      it("decodes NEW_PID_EXT", () => {
        // NEW_PID_EXT format
        // 131 - VERSION_NUMBER
        // 88 - NEW_PID_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // ID (4 bytes), Serial (4 bytes), Creation (4 bytes)
        const binary = Bitstring.fromBytes([
          131, 88, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 100, 0, 0, 0, 50, 0, 0, 0, 0,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "pid");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.deepStrictEqual(result.segments, [100, 50, 0]);
      });
      it("decodes the same NEW_PID_EXT twice into equal PIDs", () => {
        const binary = Bitstring.fromBytes([
          131, 88, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 100, 0, 0, 0, 50, 0, 0, 0, 0,
        ]);

        const result1 = binary_to_term(binary);
        const result2 = binary_to_term(binary);

        assert.isTrue(Interpreter.isStrictlyEqual(result1, result2));
      });

      it("decodes NEW_PID_EXT into a PID equal to the one the server sends", () => {
        // NEW_PID_EXT of nonode@nohost, ID=11, Serial=222, Creation=0
        const binary = Bitstring.fromBytes([
          131, 88, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 11, 0, 0, 0, 222, 0, 0, 0, 0,
        ]);

        const result = binary_to_term(binary);
        const expected = Type.pid("nonode@nohost", [11, 222, 0]);

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
        assert.strictEqual(Interpreter.compareTerms(result, expected), 0);
      });

      it("decodes PIDs of different nodes with the same serial and creation, which order by id", () => {
        // NEW_PID_EXT of a@host, ID=2, Serial=5, Creation=1
        const binary1 = Bitstring.fromBytes([
          131, 88, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 2, 0, 0, 0, 5,
          0, 0, 0, 1,
        ]);

        // NEW_PID_EXT of b@host, ID=1, Serial=5, Creation=1
        const binary2 = Bitstring.fromBytes([
          131, 88, 119, 6, 98, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0, 0, 5,
          0, 0, 0, 1,
        ]);

        const pid1 = binary_to_term(binary1);
        const pid2 = binary_to_term(binary2);

        assertBoxedTrue(Erlang["</2"](pid2, pid1));
        assertBoxedFalse(Erlang["</2"](pid1, pid2));
      });

      it("decodes the largest ID and serial of the node's own PID", () => {
        const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
          268435455,
          4294967295,
          ERTS.nodeTable.clientCreation,
        ]);

        const node = [...new TextEncoder().encode(ERTS.nodeTable.CLIENT_NODE)];

        // prettier-ignore
        const binary = Bitstring.fromBytes([
          131, 88, 119, node.length, ...node, 15, 255, 255, 255, 255, 255, 255, 255, ...clientCreationBytes,
        ]);

        assert.deepStrictEqual(binary_to_term(binary), pid);
      });

      it("raises ArgumentError for PID_EXT with a too large ID of the node's own PID", () => {
        // The creation of PID_EXT has 1 byte, so it can be the node's own only with the node left
        // out.
        const binary = Bitstring.fromBytes([
          131,
          ...local([103, 106, 16, 0, 0, 0, 0, 0, 0, 0, 0]),
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes PID_EXT with the client's node and an ID over 28 bits, as the PID of another creation", () => {
        const node = [...new TextEncoder().encode(ERTS.nodeTable.CLIENT_NODE)];

        // prettier-ignore
        const binary = Bitstring.fromBytes([
          131, 103, 119, node.length, ...node, 16, 0, 0, 0, 0, 0, 0, 0, 0,
        ]);

        assert.deepStrictEqual(
          binary_to_term(binary),
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [268435456, 0, 0]),
        );
      });

      it("raises ArgumentError for NEW_PID_EXT with a too large ID of the node's own PID", () => {
        const node = [...new TextEncoder().encode(ERTS.nodeTable.CLIENT_NODE)];

        // prettier-ignore
        const binary = Bitstring.fromBytes([
          131, 88, 119, node.length, ...node, 16, 0, 0, 0, 0, 0, 0, 0, ...clientCreationBytes,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes an ID over 28 bits of another node's PID", () => {
        // NEW_PID_EXT (88), Node=ATOM "n", ID=2^28, Serial=0, Creation=1
        const binary = Bitstring.fromBytes([
          131, 88, 100, 0, 1, 110, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1,
        ]);

        const expected = Type.pid("n", [268435456, 0, 1]);

        assert.deepStrictEqual(binary_to_term(binary), expected);
      });

      it("raises ArgumentError for NEW_PID_EXT with a non-atom node", () => {
        // NEW_PID_EXT (88), Node=SMALL_INTEGER_EXT 1 (not an atom), ID=1,
        // Serial=2, Creation=3
        const binary = Bitstring.fromBytes([
          131, 88, 97, 1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 3,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for PID_EXT with a creation over 3", () => {
        // PID_EXT (103) of node n, ID=5, Serial=0
        for (const bytes of [
          [103, 119, 1, 110, 0, 0, 0, 5, 0, 0, 0, 0, 4],
          [103, 119, 1, 110, 0, 0, 0, 5, 0, 0, 0, 0, 255],
        ]) {
          assertBoxedError(
            () => binary_to_term(Bitstring.fromBytes([131, ...bytes])),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        }
      });
    });

    describe("ports", () => {
      it("decodes PORT_EXT", () => {
        // PORT_EXT format
        // 131 - VERSION_NUMBER
        // 102 - PORT_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // ID (4 bytes), Creation (1 byte)
        const binary = Bitstring.fromBytes([
          131, 102, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 5, 0,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "port");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.deepStrictEqual(result.segments, [5, 0]);
      });

      it("decodes NEW_PORT_EXT", () => {
        // NEW_PORT_EXT format
        // 131 - VERSION_NUMBER
        // 89 - NEW_PORT_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // ID (4 bytes), Creation (4 bytes)
        const binary = Bitstring.fromBytes([
          131, 89, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 5, 0, 0, 0, 0,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "port");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.deepStrictEqual(result.segments, [5, 0]);
      });

      it("decodes V4_PORT_EXT", () => {
        // V4_PORT_EXT format (64-bit port ID)
        // 131 - VERSION_NUMBER
        // 120 - V4_PORT_EXT
        // 119 - SMALL_ATOM_UTF8_EXT
        // 13 - node name length
        // "nonode@nohost" - node name
        // ID (8 bytes), Creation (4 bytes)
        const binary = Bitstring.fromBytes([
          131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "port");
        assert.strictEqual(result.node, "nonode@nohost");
        assert.deepStrictEqual(result.segments, [5, 0]);
      });

      it("decodes a V4_PORT_EXT id over 2^53 exactly", () => {
        // ID = 2^53 + 1 = 0x0020000000000001, Creation = 0
        const binary = Bitstring.fromBytes([
          131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 32, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0,
        ]);

        const result = binary_to_term(binary);

        assert.deepStrictEqual(result.segments, [9007199254740993n, 0]);
      });

      it("decodes V4_PORT_EXT ids either side of 2^53 into different ports", () => {
        // IDs 2^53 = 0x0020000000000000 and 2^53 + 1, Creation = 0
        const binary1 = Bitstring.fromBytes([
          131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        ]);

        const binary2 = Bitstring.fromBytes([
          131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 32, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0,
        ]);

        const result1 = binary_to_term(binary1);
        const result2 = binary_to_term(binary2);

        assert.isFalse(Interpreter.isStrictlyEqual(result1, result2));
      });

      it("decodes the same V4_PORT_EXT twice into equal ports", () => {
        const binary = Bitstring.fromBytes([
          131, 120, 119, 13, 110, 111, 110, 111, 100, 101, 64, 110, 111, 104,
          111, 115, 116, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0,
        ]);

        const result1 = binary_to_term(binary);
        const result2 = binary_to_term(binary);

        assert.isTrue(Interpreter.isStrictlyEqual(result1, result2));
      });

      it("raises ArgumentError for V4_PORT_EXT with a non-atom node", () => {
        // V4_PORT_EXT (120), Node=SMALL_INTEGER_EXT 1 (not an atom), ID=5
        // (8 bytes), Creation=0 (4 bytes)
        const binary = Bitstring.fromBytes([
          131, 120, 97, 1, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for PORT_EXT with a creation over 3", () => {
        // PORT_EXT (102) of node n, ID=5
        for (const bytes of [
          [102, 119, 1, 110, 0, 0, 0, 5, 4],
          [102, 119, 1, 110, 0, 0, 0, 5, 255],
        ]) {
          assertBoxedError(
            () => binary_to_term(Bitstring.fromBytes([131, ...bytes])),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        }
      });

      it("decodes the largest ID of the node's own port", () => {
        const node = [119, 15, ...Buffer.from(ERTS.nodeTable.CLIENT_NODE)];

        // ID=2^60 - 1
        const binary = Bitstring.fromBytes([
          ...[131, 120, ...node],
          ...[15, 255, 255, 255, 255, 255, 255, 255, ...clientCreationBytes],
        ]);

        assert.deepStrictEqual(
          binary_to_term(binary),
          Type.port(ERTS.nodeTable.CLIENT_NODE, [
            0xfffffffffffffffn,
            ERTS.nodeTable.clientCreation,
          ]),
        );
      });

      it("raises ArgumentError for V4_PORT_EXT with a too large ID of the node's own port", () => {
        const node = [119, 15, ...Buffer.from(ERTS.nodeTable.CLIENT_NODE)];

        // ID=2^60
        const binary = Bitstring.fromBytes([
          ...[131, 120, ...node],
          ...[16, 0, 0, 0, 0, 0, 0, 0, ...clientCreationBytes],
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("decodes an ID over 60 bits of another node's port", () => {
        // ID=2^60, Creation=0
        const binary = Bitstring.fromBytes([
          ...[131, 120, 119, 1, 110],
          ...[16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        ]);

        assert.deepStrictEqual(
          binary_to_term(binary),
          Type.port("n", [0x1000000000000000n, 0]),
        );
      });
    });

    describe("exports (function captures)", () => {
      it("decodes EXPORT_EXT (function capture)", () => {
        // &Enum.map/2
        // :erlang.term_to_binary(&Enum.map/2) =
        // <<131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109, 119, 3, 109, 97, 112, 97, 2>>
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 97, 2,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(Type.typeOf(result), "anonymous_function");
        assert.strictEqual(result.capturedModule, "Enum");
        assert.strictEqual(result.capturedFunction, "map");
        assert.strictEqual(result.arity, 2);
      });

      it("decodes a capture of an Elixir function that can be called", () => {
        // :erlang.term_to_binary(&Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1.fun_2/2)
        const binary = Bitstring.fromBytes([
          131, 113, 119, 60, 69, 108, 105, 120, 105, 114, 46, 72, 111, 108, 111,
          103, 114, 97, 109, 46, 84, 101, 115, 116, 46, 70, 105, 120, 116, 117,
          114, 101, 115, 46, 69, 120, 74, 115, 67, 111, 110, 115, 105, 115, 116,
          101, 110, 99, 121, 46, 69, 114, 108, 97, 110, 103, 46, 77, 111, 100,
          117, 108, 101, 49, 119, 5, 102, 117, 110, 95, 50, 97, 2,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(
          result.capturedModule,
          "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        );

        assert.deepStrictEqual(
          Interpreter.callAnonymousFunction(result, [integer3, integer4]),
          Type.integer(7),
        );
      });

      it("decodes a capture of an Erlang function that can be called", () => {
        // :erlang.term_to_binary(&:erlang.+/2)
        const binary = Bitstring.fromBytes([
          131, 113, 119, 6, 101, 114, 108, 97, 110, 103, 119, 1, 43, 97, 2,
        ]);

        const result = binary_to_term(binary);

        assert.strictEqual(result.capturedModule, ":erlang");

        assert.deepStrictEqual(
          Interpreter.callAnonymousFunction(result, [integer2, integer3]),
          integer5,
        );
      });

      it("decodes a capture equal to the one make_fun/3 gives", () => {
        const make_fun = Erlang["make_fun/3"];

        // :erlang.term_to_binary(&Enum.map/2)
        const elixirBinary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 97, 2,
        ]);

        // :erlang.term_to_binary(&:erlang.+/2)
        const erlangBinary = Bitstring.fromBytes([
          131, 113, 119, 6, 101, 114, 108, 97, 110, 103, 119, 1, 43, 97, 2,
        ]);

        assertBoxedTrue(
          Erlang["=:=/2"](
            binary_to_term(elixirBinary),
            make_fun(Type.alias("Enum"), Type.atom("map"), integer2),
          ),
        );

        assertBoxedTrue(
          Erlang["=:=/2"](
            binary_to_term(erlangBinary),
            make_fun(Type.atom("erlang"), Type.atom("+"), integer2),
          ),
        );
      });

      it("decodes EXPORT_EXT with arity encoded as INTEGER_EXT", () => {
        // &Enum.map/2 with Arity = INTEGER_EXT 2
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 98, 0, 0, 0, 2,
        ]);

        assert.strictEqual(binary_to_term(binary).arity, 2);
      });

      it("decodes EXPORT_EXT with the maximum arity 255", () => {
        // &Enum.map/255
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 97, 255,
        ]);

        assert.strictEqual(binary_to_term(binary).arity, 255);
      });

      it("raises ArgumentError for EXPORT_EXT with non-atom module", () => {
        // EXPORT_EXT (113), Module = SMALL_INTEGER_EXT 5 (not an atom),
        // Function = ATOM_EXT "f", Arity = SMALL_INTEGER_EXT 2
        const binary = Bitstring.fromBytes([
          131, 113, 97, 5, 100, 0, 1, 102, 97, 2,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for EXPORT_EXT with non-atom function", () => {
        // EXPORT_EXT (113), Module = ATOM_EXT "m", Function = SMALL_INTEGER_EXT 5,
        // Arity = SMALL_INTEGER_EXT 2
        const binary = Bitstring.fromBytes([
          131, 113, 100, 0, 1, 109, 97, 5, 97, 2,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for EXPORT_EXT with non-integer arity", () => {
        // EXPORT_EXT (113), Module = ATOM_EXT "m", Function = ATOM_EXT "f",
        // Arity = ATOM_EXT "a" (not an integer)
        const binary = Bitstring.fromBytes([
          131, 113, 100, 0, 1, 109, 100, 0, 1, 102, 100, 0, 1, 97,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for EXPORT_EXT with arity over 255", () => {
        // &Enum.map with Arity = INTEGER_EXT 256
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 98, 0, 0, 1, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for EXPORT_EXT with negative arity", () => {
        // &Enum.map with Arity = INTEGER_EXT -1
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 98, 255, 255, 255, 255,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for EXPORT_EXT with arity encoded as SMALL_BIG_EXT", () => {
        // &Enum.map with Arity = SMALL_BIG_EXT 2
        const binary = Bitstring.fromBytes([
          131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
          119, 3, 109, 97, 112, 110, 1, 0, 2,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("local funs", () => {
      const textBytes = (text) =>
        Array.from(text, (char) => char.charCodeAt(0));

      const uint32Bytes = (value) => [
        (value >>> 24) & 255,
        (value >>> 16) & 255,
        (value >>> 8) & 255,
        value & 255,
      ];

      const beamPidBytes = [
        88,
        119,
        13,
        ...textBytes("nonode@nohost"),
        ...new Array(12).fill(0),
      ];

      // The node atom of the identifiers the browser makes, "hologram_client".
      const clientPidBytes = [
        88,
        119,
        15,
        ...textBytes("hologram_client"),
        ...new Array(8).fill(0),
        ...clientCreationBytes,
      ];

      const invalidTermMsg = buildArgumentErrorMsg(
        1,
        "invalid external representation of a term",
      );

      // Mirrors new_fun_binary/3 in the consistency test: the NEW_FUN_EXT bytes of a fun of the
      // module, with each of the 16 new uniq bytes equal to newUniqByte. env holds the bytes of
      // each env term, and the old index, old uniq, pid and module options the bytes of their terms.
      const newFunBytes = (
        moduleName,
        newUniqByte,
        {
          index = 0,
          arity = 1,
          env = [],
          numFree = env.length,
          module = [119, moduleName.length, ...textBytes(moduleName)],
          oldIndex = [97, index],
          oldUniq = [97, 123],
          pid = beamPidBytes,
          size = null,
        } = {},
      ) => {
        const rest = [
          arity,
          ...new Array(16).fill(newUniqByte),
          ...uint32Bytes(index),
          ...uint32Bytes(numFree),
          ...module,
          ...oldIndex,
          ...oldUniq,
          ...pid,
          ...env.flat(),
        ];

        return [131, 112, ...uint32Bytes(size ?? rest.length + 4), ...rest];
      };

      const newFunBinary = (...args) =>
        Bitstring.fromBytes(newFunBytes(...args));

      const newUniq = (byte) => Bitstring.fromBytes(new Array(16).fill(byte));

      const funInfoItem = (fun, item) =>
        Type.tupleGet(Erlang["fun_info/2"](fun, Type.atom(item)), 1);

      const raiseCall = (fun, args) => {
        try {
          Interpreter.callAnonymousFunction(fun, args);
        } catch (error) {
          return error;
        }

        assert.fail("nothing was raised");
      };

      it("decodes NEW_FUN_EXT of a fun with no env", () => {
        const fun = binary_to_term(newFunBinary("erlang_test_fun_no_env", 1));

        const expectedInfo = {
          pid: ERTS.INIT_PID,
          module: Type.atom("erlang_test_fun_no_env"),
          new_index: integer0,
          new_uniq: newUniq(1),
          index: integer0,
          uniq: integer123,
          name: Type.list(),
          arity: integer1,
          env: Type.list(),
          type: Type.atom("local"),
        };

        for (const [item, expected] of Object.entries(expectedInfo)) {
          assertBoxedStrictEqual(funInfoItem(fun, item), expected);
        }

        assert.strictEqual(
          Interpreter.inspect(fun),
          "#Function<0.123/1 in :erlang_test_fun_no_env>",
        );
      });

      it("decodes NEW_FUN_EXT of a fun with env", () => {
        // 1, :a and "x"
        const env = [
          [97, 1],
          [119, 1, 97],
          [109, 0, 0, 0, 1, 120],
        ];

        const binary = newFunBinary("erlang_test_fun_env", 2, {
          index: 2,
          arity: 2,
          env,
        });

        const fun = binary_to_term(binary);

        assertBoxedStrictEqual(
          funInfoItem(fun, "env"),
          Type.list([integer1, atomA, Type.bitstring("x")]),
        );

        assertBoxedStrictEqual(funInfoItem(fun, "arity"), integer2);

        assert.strictEqual(
          Interpreter.inspect(fun),
          "#Function<2.123/2 in :erlang_test_fun_env>",
        );
      });

      it("decodes NEW_FUN_EXT with a wrong size", () => {
        const binary = newFunBinary("erlang_test_fun_wrong_size", 3, {size: 0});

        assertBoxedStrictEqual(
          funInfoItem(binary_to_term(binary), "module"),
          Type.atom("erlang_test_fun_wrong_size"),
        );
      });

      it("decodes NEW_FUN_EXT with the new index 2^32 - 1 as -1", () => {
        const binary = newFunBinary("erlang_test_fun_max_index", 4, {
          index: 0xffffffff,
          oldIndex: [98, 255, 255, 255, 255],
        });

        const fun = binary_to_term(binary);

        assertBoxedStrictEqual(funInfoItem(fun, "new_index"), Type.integer(-1));

        assertBoxedStrictEqual(funInfoItem(fun, "index"), Type.integer(-1));
      });

      it("decodes NEW_FUN_EXT with an old index other than the new index", () => {
        const binary = newFunBinary("erlang_test_fun_old_index", 5, {
          index: 3,
          oldIndex: [97, 9],
        });

        const fun = binary_to_term(binary);

        assertBoxedStrictEqual(funInfoItem(fun, "new_index"), integer3);
        assertBoxedStrictEqual(funInfoItem(fun, "index"), Type.integer(9));

        assert.strictEqual(
          Interpreter.inspect(fun),
          "#Function<3.123/1 in :erlang_test_fun_old_index>",
        );

        // From the arity through the old uniq, since the pid's node and so the size differ.
        const length = 1 + 16 + 4 + 4 + 2 + 25 + 2 + 2;

        assert.deepStrictEqual(
          Bitstring.toBytes(Erlang["term_to_binary/1"](fun)).subarray(
            6,
            6 + length,
          ),
          Bitstring.toBytes(binary).subarray(6, 6 + length),
        );
      });

      it("decodes NEW_FUN_EXT with the pid as PID_EXT", () => {
        const pid = [
          103,
          119,
          13,
          ...textBytes("nonode@nohost"),
          ...new Array(9).fill(0),
        ];

        const binary = newFunBinary("erlang_test_fun_old_pid", 6, {pid});

        assertBoxedStrictEqual(
          funInfoItem(binary_to_term(binary), "module"),
          Type.atom("erlang_test_fun_old_pid"),
        );
      });

      it("calling a fun decoded from NEW_FUN_EXT whose module isn't there raises UndefinedFunctionError", () => {
        const fun = binary_to_term(newFunBinary("erlang_test_fun_call", 7));
        const error = raiseCall(fun, [integer1]);

        // eslint-disable-next-line hologram/no-term-field-access -- not a term
        assert.deepStrictEqual(error.value, Type.atom("undef"));
      });

      it("funs decoded from NEW_FUN_EXT are == when only their new uniqs differ, and not ===", () => {
        const binary = newFunBinary("erlang_test_fun_equality", 8, {
          env: [[97, 1]],
        });

        const otherVersionBinary = newFunBinary("erlang_test_fun_equality", 9, {
          env: [[97, 1]],
        });

        const fun = binary_to_term(binary);
        const otherVersionFun = binary_to_term(otherVersionBinary);

        assert.isTrue(Interpreter.isEqual(fun, binary_to_term(binary)));
        assert.isTrue(Interpreter.isStrictlyEqual(fun, binary_to_term(binary)));
        assert.isTrue(Interpreter.isEqual(fun, otherVersionFun));
        assert.isFalse(Interpreter.isStrictlyEqual(fun, otherVersionFun));

        const map = Type.map([
          [fun, integer1],
          [otherVersionFun, integer2],
        ]);

        assertBoxedStrictEqual(Erlang["map_size/1"](map), integer2);
      });

      it("raises ArgumentError for NEW_FUN_EXT with the old index as SMALL_BIG_EXT", () => {
        const binary = newFunBinary("erlang_test_fun_big_old_index", 10, {
          oldIndex: [110, 1, 0, 0],
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for NEW_FUN_EXT with the old uniq as SMALL_BIG_EXT", () => {
        const binary = newFunBinary("erlang_test_fun_big_old_uniq", 11, {
          oldUniq: [110, 1, 0, 123],
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for NEW_FUN_EXT with over 255 free vars", () => {
        const binary = newFunBinary("erlang_test_fun_num_free", 12, {
          numFree: 256,
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for NEW_FUN_EXT with a module that isn't an atom", () => {
        const binary = newFunBinary("erlang_test_fun_bad_module", 13, {
          module: [97, 5],
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for NEW_FUN_EXT with the old index as a float", () => {
        const binary = newFunBinary("erlang_test_fun_float_old_index", 14, {
          oldIndex: [70, 0, 0, 0, 0, 0, 0, 0, 0],
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for NEW_FUN_EXT with an atom as the pid", () => {
        const binary = newFunBinary("erlang_test_fun_atom_pid", 15, {
          pid: [119, 1, 120],
        });

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      it("raises ArgumentError for truncated NEW_FUN_EXT", () => {
        const bytes = newFunBytes("erlang_test_fun_truncated", 16, {
          env: [[97, 1]],
        });

        const truncated = Bitstring.fromBytes(bytes.slice(0, -1));

        assertBoxedError(
          () => binary_to_term(truncated),
          "ArgumentError",
          invalidTermMsg,
        );
      });

      // Client only from here: the BEAM's funs of loaded modules are in the funs_test run tests.

      it("decodes NEW_FUN_EXT of a fun whose code the page holds", () => {
        Interpreter.defineCompiledLambda(
          "erlang_test_fun_registered",
          "-adder/1-fun-0-",
          2,
          0,
          123,
          (x, n) => Type.tuple([x, n]),
          newUniq(17),
        );

        const binary = newFunBinary("erlang_test_fun_registered", 17, {
          env: [[97, 10]],
        });

        const fun = binary_to_term(binary);

        assertBoxedStrictEqual(
          funInfoItem(fun, "name"),
          Type.atom("-adder/1-fun-0-"),
        );

        assertBoxedStrictEqual(
          Interpreter.callAnonymousFunction(fun, [integer1]),
          Type.tuple([integer1, integer10]),
        );
      });

      it("decodes NEW_FUN_EXT with another old index and old uniq as the fun of the code the page holds", () => {
        const lambda = (x) => x;

        Interpreter.defineCompiledLambda(
          "erlang_test_fun_registered_old",
          "-adder/1-fun-0-",
          1,
          0,
          123,
          lambda,
          newUniq(20),
        );

        const original = Type.compiledFunction(
          Type.atom("erlang_test_fun_registered_old"),
          "-adder/1-fun-0-",
          1,
          0,
          123,
          [],
          lambda,
          newUniq(20),
        );

        const binary = newFunBinary("erlang_test_fun_registered_old", 20, {
          oldIndex: [97, 9],
          oldUniq: [97, 124],
        });

        const fun = binary_to_term(binary);

        assertBoxedStrictEqual(funInfoItem(fun, "index"), integer0);
        assertBoxedStrictEqual(funInfoItem(fun, "uniq"), Type.integer(123));
        assert.isTrue(Interpreter.isStrictlyEqual(fun, original));
      });

      it("keeps the old index and old uniq of a decoded fun whose code the page gets later", () => {
        const binary = newFunBinary("erlang_test_fun_registered_later", 21, {
          oldIndex: [97, 9],
          oldUniq: [97, 124],
        });

        const fun = binary_to_term(binary);

        Interpreter.defineCompiledLambda(
          "erlang_test_fun_registered_later",
          "-adder/1-fun-0-",
          1,
          0,
          123,
          (x) => x,
          newUniq(21),
        );

        assertBoxedStrictEqual(
          Interpreter.callAnonymousFunction(fun, [integer1]),
          integer1,
        );

        assertBoxedStrictEqual(funInfoItem(fun, "index"), Type.integer(9));
        assertBoxedStrictEqual(funInfoItem(fun, "uniq"), Type.integer(124));
      });

      it("decodes NEW_FUN_EXT of another version of a module the page holds", () => {
        Interpreter.defineCompiledLambda(
          "erlang_test_fun_other_version",
          "-adder/1-fun-0-",
          1,
          0,
          123,
          (x) => x,
          newUniq(18),
        );

        const binary = newFunBinary("erlang_test_fun_other_version", 19);
        const fun = binary_to_term(binary);

        assert.strictEqual(fun.lambda, Interpreter.PENDING_LAMBDA);

        const error = raiseCall(fun, [integer1]);

        assert.deepStrictEqual(
          // eslint-disable-next-line hologram/no-term-field-access -- not a term
          error.value,
          Type.tuple([Type.atom("badfun"), fun]),
        );
      });

      it("encodes a decoded fun to the same bytes, but for the pid", () => {
        const env = [[97, 1]];
        const binary = newFunBinary("erlang_test_fun_reencoded", 20, {env});

        const expected = newFunBytes("erlang_test_fun_reencoded", 20, {
          env,
          pid: clientPidBytes,
        });

        assert.deepStrictEqual(
          Bitstring.toBytes(Erlang["term_to_binary/1"](binary_to_term(binary))),
          Uint8Array.from(expected),
        );
      });

      // Such funs are encoded with their uniq as the index and the old uniq, so no lambda has them.
      it("decodes a fun of the Elixir-to-JS compiler as a fun without code", () => {
        const fun = Type.anonymousFunction(
          1,
          [],
          contextFixture({module: "M"}),
        );

        const result = binary_to_term(Erlang["term_to_binary/1"](fun));

        assert.strictEqual(result.lambda, Interpreter.PENDING_LAMBDA);
        assert.isFalse(Interpreter.isEqual(result, fun));
      });
    });

    describe("native records", () => {
      it("decodes RECORD_EXT of an exported record, fields in declaration order", () => {
        // :erlang.term_to_binary(#my_mod:my_rec{y = 1, x = 2}), exported
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 2, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 119, 1, 121, 119, 1, 120, 97, 1, 97, 2,
        ]);

        assertBoxedStrictEqual(
          binary_to_term(binary),
          nativeRecordFixture([Type.integer(1), Type.integer(2)], {
            module: "my_mod",
            name: "my_rec",
            isExported: true,
            fieldNames: ["y", "x"],
          }),
        );
      });

      it("decodes RECORD_EXT of a non-exported record", () => {
        // :erlang.term_to_binary(#my_mod:my_rec{x = 1}), not exported
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 1, 0, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 119, 1, 120, 97, 1,
        ]);

        assertBoxedStrictEqual(
          binary_to_term(binary),
          nativeRecordFixture([Type.integer(1)], {
            module: "my_mod",
            name: "my_rec",
            isExported: false,
            fieldNames: ["x"],
          }),
        );
      });

      it("decodes RECORD_EXT without fields", () => {
        // :erlang.term_to_binary(#my_mod:my_rec{}), exported
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 0, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99,
        ]);

        assertBoxedStrictEqual(
          binary_to_term(binary),
          nativeRecordFixture([], {
            module: "my_mod",
            name: "my_rec",
            isExported: true,
            fieldNames: [],
          }),
        );
      });

      it("decodes RECORD_EXT nested in a record and a tuple", () => {
        // {#my_mod:my_rec{x = #my_mod:my_rec{x = 1}}, 5}, the inner record not exported
        const binary = Bitstring.fromBytes([
          131, 104, 2, 67, 0, 0, 0, 1, 1, 119, 6, 109, 121, 95, 109, 111, 100,
          119, 6, 109, 121, 95, 114, 101, 99, 119, 1, 120, 67, 0, 0, 0, 1, 0,
          119, 6, 109, 121, 95, 109, 111, 100, 119, 6, 109, 121, 95, 114, 101,
          99, 119, 1, 120, 97, 1, 97, 5,
        ]);

        assertBoxedStrictEqual(
          binary_to_term(binary),
          Type.tuple([
            nativeRecordFixture(
              [
                nativeRecordFixture([Type.integer(1)], {
                  module: "my_mod",
                  name: "my_rec",
                  isExported: false,
                  fieldNames: ["x"],
                }),
              ],
              {
                module: "my_mod",
                name: "my_rec",
                isExported: true,
                fieldNames: ["x"],
              },
            ),
            Type.integer(5),
          ]),
        );
      });

      it("decodes RECORD_EXT with Latin-1 atoms", () => {
        // Module = SMALL_ATOM_EXT, Name and field name = ATOM_EXT
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 1, 1, 115, 1, 233, 100, 0, 1, 114, 100, 0, 1, 102,
          97, 1,
        ]);

        assertBoxedStrictEqual(
          binary_to_term(binary),
          nativeRecordFixture([Type.integer(1)], {
            module: "é",
            name: "r",
            isExported: true,
            fieldNames: ["f"],
          }),
        );
      });

      it("decodes records of one type into records that share a definition", () => {
        // [#my_mod:my_rec{x = 1}, #my_mod:my_rec{x = 2}]
        const binary = Bitstring.fromBytes([
          131, 108, 0, 0, 0, 2, 67, 0, 0, 0, 1, 1, 119, 6, 109, 121, 95, 109,
          111, 100, 119, 6, 109, 121, 95, 114, 101, 99, 119, 1, 120, 97, 1, 67,
          0, 0, 0, 1, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6, 109, 121,
          95, 114, 101, 99, 119, 1, 120, 97, 2, 106,
        ]);

        const [record1, record2] = Type.listToArray(binary_to_term(binary));

        assert.strictEqual(
          Type.nativeRecordDefinitionOf(record1),
          Type.nativeRecordDefinitionOf(record2),
        );
      });

      it("decodes a record into one that shares its definition with a record from the server's JSON", () => {
        const fromJson = Deserializer.deserialize(
          '[4,{"t":"nr","m":"amy_mod","n":"amy_rec","e":"atrue","d":[["ax","i1"]]}]',
        );

        // #my_mod:my_rec{x = 2}
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 1, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 119, 1, 120, 97, 2,
        ]);

        const fromEtf = binary_to_term(binary);

        assert.strictEqual(
          Type.nativeRecordDefinitionOf(fromEtf),
          Type.nativeRecordDefinitionOf(fromJson),
        );

        assert.deepStrictEqual(Type.nativeRecordValues(fromJson), [
          Type.integer(1),
        ]);

        assert.deepStrictEqual(Type.nativeRecordValues(fromEtf), [
          Type.integer(2),
        ]);
      });

      it("raises ArgumentError for RECORD_EXT with an exported byte other than 0 and 1", () => {
        // my_mod:my_rec, exported byte = 2
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 0, 2, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for RECORD_EXT with non-atom module", () => {
        // Module = SMALL_INTEGER_EXT 1
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 0, 1, 97, 1, 119, 6, 109, 121, 95, 114, 101, 99,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for RECORD_EXT with non-atom name", () => {
        // Name = SMALL_INTEGER_EXT 1
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 0, 1, 119, 6, 109, 121, 95, 109, 111, 100, 97, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for RECORD_EXT with non-atom field name", () => {
        // field name = SMALL_INTEGER_EXT 1
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 1, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 97, 1, 97, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for RECORD_EXT with duplicate field names", () => {
        // field names x, y, x
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 3, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 119, 1, 120, 119, 1, 121, 119, 1, 120, 97,
          1, 97, 2, 97, 3,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for RECORD_EXT with field count exceeding data", () => {
        // 2 fields, 1 value
        const binary = Bitstring.fromBytes([
          131, 67, 0, 0, 0, 2, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
          109, 121, 95, 114, 101, 99, 119, 1, 120, 119, 1, 121, 97, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("complex nested structures", () => {
      it("decodes Code.fetch_docs/1 style tuple", () => {
        // :erlang.term_to_binary({:docs_v1, 1, :elixir, "text/markdown", %{}, %{}, []})
        const binary = Bitstring.fromBytes([
          131, 104, 7, 119, 7, 100, 111, 99, 115, 95, 118, 49, 97, 1, 119, 6,
          101, 108, 105, 120, 105, 114, 109, 0, 0, 0, 13, 116, 101, 120, 116,
          47, 109, 97, 114, 107, 100, 111, 119, 110, 116, 0, 0, 0, 0, 116, 0, 0,
          0, 0, 106,
        ]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.atom("docs_v1"),
            Type.integer(1),
            Type.atom("elixir"),
            Type.bitstring("text/markdown"),
            Type.map([]),
            Type.map([]),
            Type.list([]),
          ]),
        );
      });

      it("decodes complex nested structure", () => {
        // :erlang.term_to_binary(
        //   {:docs_v1, 1, :elixir, "text/markdown",
        //    %{"en" => "Module docs"}, %{since: "1.0.0"},
        //    [{{:function, :my_func, 2}, 10, ["signature"], %{}, %{}}]}
        // )
        // Exercises populated maps, nested tuples, and lists - paths the
        // empty-containers Code.fetch_docs test does not reach.
        const binary = Bitstring.fromBytes([
          131, 104, 7, 119, 7, 100, 111, 99, 115, 95, 118, 49, 97, 1, 119, 6,
          101, 108, 105, 120, 105, 114, 109, 0, 0, 0, 13, 116, 101, 120, 116,
          47, 109, 97, 114, 107, 100, 111, 119, 110, 116, 0, 0, 0, 1, 109, 0, 0,
          0, 2, 101, 110, 109, 0, 0, 0, 11, 77, 111, 100, 117, 108, 101, 32,
          100, 111, 99, 115, 116, 0, 0, 0, 1, 119, 5, 115, 105, 110, 99, 101,
          109, 0, 0, 0, 5, 49, 46, 48, 46, 48, 108, 0, 0, 0, 1, 104, 5, 104, 3,
          119, 8, 102, 117, 110, 99, 116, 105, 111, 110, 119, 7, 109, 121, 95,
          102, 117, 110, 99, 97, 2, 97, 10, 108, 0, 0, 0, 1, 109, 0, 0, 0, 9,
          115, 105, 103, 110, 97, 116, 117, 114, 101, 106, 116, 0, 0, 0, 0, 116,
          0, 0, 0, 0, 106,
        ]);

        const result = binary_to_term(binary);

        const expected = Type.tuple([
          Type.atom("docs_v1"),
          Type.integer(1),
          Type.atom("elixir"),
          Type.bitstring("text/markdown"),
          Type.map([[Type.bitstring("en"), Type.bitstring("Module docs")]]),
          Type.map([[Type.atom("since"), Type.bitstring("1.0.0")]]),
          Type.list([
            Type.tuple([
              Type.tuple([
                Type.atom("function"),
                Type.atom("my_func"),
                Type.integer(2),
              ]),
              Type.integer(10),
              Type.list([Type.bitstring("signature")]),
              Type.map([]),
              Type.map([]),
            ]),
          ]),
        ]);

        assertBoxedStrictEqual(result, expected);
      });
    });

    describe("deeply nested terms", () => {
      // The bytes a level starts with and the ones it ends with, for each shape.
      const encodings = {
        improperList: [
          [108, 0, 0, 0, 1],
          [97, 1],
        ],
        list: [[108, 0, 0, 0, 1], [106]],
        mapKey: [
          [116, 0, 0, 0, 1],
          [97, 1],
        ],
        mapValue: [[116, 0, 0, 0, 1, 119, 1, 97], []],
        tuple: [[104, 1], []],
      };

      const encodeNested = (shapes, leafBytes, depth = DEEP_NESTING) => {
        const opening = [];
        const closing = [];

        for (let i = 0; i < depth; ++i) {
          const shape = shapes[i % shapes.length];
          opening.push(encodings[shape][0]);
          closing.push(encodings[shape][1]);
        }

        return Bitstring.fromBytes(
          [131, opening, leafBytes, closing.reverse()].flat(2),
        );
      };

      for (const shape of Object.keys(encodings)) {
        it(shape, () => {
          const result = binary_to_term(encodeNested([shape], [97, 1]));

          assert.isTrue(
            Interpreter.isStrictlyEqual(result, deepTermFixture(shape)),
          );
        });
      }

      it("mix", () => {
        const shapes = Object.keys(encodings);
        const result = binary_to_term(encodeNested(shapes, [97, 1]));

        let expected = Type.integer(1);

        for (let i = DEEP_NESTING - 1; i >= 0; --i) {
          expected = deepTermFixture(shapes[i % shapes.length], {
            depth: 1,
            leaf: expected,
          });
        }

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("RECORD_EXT", () => {
        // #my_mod:my_rec{x = ...}, not exported
        const opening = Array(DEEP_NESTING).fill([
          67, 0, 0, 0, 1, 0, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6, 109,
          121, 95, 114, 101, 99, 119, 1, 120,
        ]);

        const result = binary_to_term(
          Bitstring.fromBytes([131, opening, 97, 1].flat(2)),
        );

        let expected = Type.integer(1);

        for (let i = 0; i < DEEP_NESTING; ++i) {
          expected = nativeRecordFixture([expected], {
            module: "my_mod",
            name: "my_rec",
            isExported: false,
            fieldNames: ["x"],
          });
        }

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("LIST_EXT in the tail of LIST_EXT", () => {
        const opening = Array(DEEP_NESTING).fill([108, 0, 0, 0, 1, 97, 1]);

        const result = binary_to_term(
          Bitstring.fromBytes([131, opening, 106].flat(2)),
        );

        const expected = Type.list(Array(DEEP_NESTING).fill(Type.integer(1)));

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });

      it("LIST_EXT with length 0 in the tail of LIST_EXT with length 0", () => {
        const opening = Array(DEEP_NESTING).fill([108, 0, 0, 0, 0]);

        const result = binary_to_term(
          Bitstring.fromBytes([131, opening, 97, 1].flat(2)),
        );

        assertBoxedStrictEqual(result, Type.integer(1));
      });

      it("map with several keys on each level of nested keys", () => {
        // MAP_EXT (116) with arity 2: a nested map => 1, then 5 => 6
        const opening = Array(DEEP_NESTING).fill([116, 0, 0, 0, 2]);
        const closing = Array(DEEP_NESTING).fill([97, 1, 97, 5, 97, 6]);

        const result = binary_to_term(
          Bitstring.fromBytes([131, opening, 97, 1, closing].flat(2)),
        );

        let expected = Type.integer(1);

        for (let i = 0; i < DEEP_NESTING; ++i) {
          expected = Type.map([
            [expected, Type.integer(1)],
            [Type.integer(5), Type.integer(6)],
          ]);
        }

        assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
      });
    });

    describe("compressed terms", () => {
      it("decodes compressed term (COMPRESSED tag 80) with repeated string", () => {
        // Real Erlang-generated compressed term for String.duplicate("hello", 100)
        // Generated with: :erlang.term_to_binary(String.duplicate("hello", 100), [compressed: 9])
        // Format: 131 (version) + 80 (COMPRESSED) + uncompressed_size (4 bytes) + zlib compressed data
        // Uncompressed size = 505 bytes
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154,
          147, 147, 63, 74, 140, 40, 2, 0, 21, 94, 209, 51,
        ]);

        const result = binary_to_term(binary);
        const expected = Type.bitstring("hello".repeat(100));

        assertBoxedStrictEqual(result, expected);
      });

      it("decodes compressed term with list of tuples", () => {
        // Real Erlang-generated compressed term for a list of 50 identical tuples
        // Generated with: :erlang.term_to_binary(List.duplicate({:ok, 42}, 50), [compressed: 9])
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 1, 150, 120, 218, 203, 97, 96, 96, 48, 202, 96, 42,
          103, 202, 207, 78, 212, 26, 165, 7, 7, 157, 5, 0, 189, 136, 115, 25,
        ]);

        const result = binary_to_term(binary);
        const expectedTuple = Type.tuple([Type.atom("ok"), Type.integer(42)]);
        const expectedList = Type.list(Array(50).fill(expectedTuple));

        assertBoxedStrictEqual(result, expectedList);
      });

      it("returns the term, not a promise", () => {
        // :erlang.term_to_binary(String.duplicate("hello", 100), [compressed: 9])
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154,
          147, 147, 63, 74, 140, 40, 2, 0, 21, 94, 209, 51,
        ]);

        const result = binary_to_term(binary);

        assert.isFalse(result instanceof Promise);
        assert.isTrue(Type.isBinary(result));
      });

      it("ignores bytes after the compressed data", () => {
        // The term of the first test with 3 bytes added
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146, 145, 154,
          147, 147, 63, 74, 140, 40, 2, 0, 21, 94, 209, 51, 99, 99, 99,
        ]);

        const result = binary_to_term(binary);
        const expected = Type.bitstring("hello".repeat(100));

        assertBoxedStrictEqual(result, expected);
      });

      it("raises ArgumentError for compressed term with truncated uncompressed size", () => {
        // COMPRESSED tag but missing uncompressed size bytes
        const binary = Bitstring.fromBytes(
          [131, 80, 0, 0], // Only 2 bytes of size instead of 4
        );

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for compressed term with invalid zlib data", () => {
        // COMPRESSED tag with invalid compressed data
        const binary = Bitstring.fromBytes([
          131,
          80,
          0,
          0,
          0,
          2, // version, COMPRESSED tag, uncompressed size = 2
          255,
          255,
          255, // invalid zlib data
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for compressed term with size mismatch", () => {
        // The term of the first test, with a size 1 byte lower and 1 byte higher than its 505 bytes
        for (const sizeByte of [248, 250]) {
          const binary = Bitstring.fromBytes([
            131,
            80,
            0,
            0,
            1,
            sizeByte,
            120,
            218,
            203,
            101,
            96,
            96,
            252,
            146,
            145,
            154,
            147,
            147,
            63,
            74,
            140,
            40,
            2,
            0,
            21,
            94,
            209,
            51,
          ]);

          assertBoxedError(
            () => binary_to_term(binary),
            "ArgumentError",
            buildArgumentErrorMsg(
              1,
              "invalid external representation of a term",
            ),
          );
        }
      });

      it("raises ArgumentError for nested COMPRESSED tag", () => {
        // SMALL_TUPLE_EXT (104) of arity 1 wrapping a real COMPRESSED-prefixed
        // payload (the same zlib stream used by the "decodes compressed term
        // (COMPRESSED tag 80) with repeated string" test). OTP accepts COMPRESSED
        // only at the top level - any tag 80 reached recursively is rejected.
        const binary = Bitstring.fromBytes([
          131, 104, 1, 80, 0, 0, 1, 249, 120, 218, 203, 101, 96, 96, 252, 146,
          145, 154, 147, 147, 63, 74, 140, 40, 2, 0, 21, 94, 209, 51,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("ignores bytes after the term inside the compressed data", () => {
        // <<97, 5, 1, 2, 3>> compressed with :zlib.compress/1
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 0, 5, 120, 156, 75, 100, 101, 100, 98, 6, 0, 2, 8, 0,
          109,
        ]);

        assertBoxedStrictEqual(binary_to_term(binary), integer5);
      });

      it("raises ArgumentError for compressed data without a term", () => {
        // <<>> compressed with :zlib.compress/1
        const binary = Bitstring.fromBytes([
          131, 80, 0, 0, 0, 0, 120, 156, 3, 0, 0, 0, 0, 1,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });

    describe("local form", () => {
      const clientNode = ERTS.nodeTable.CLIENT_NODE;
      const clientCreation = ERTS.nodeTable.clientCreation;
      const ownPid = Type.pid(clientNode, [5, 6, clientCreation]);

      // NEW_PID_EXT with NIL_EXT in place of the node.
      const ownPidBytes = [88, 106, 0, 0, 0, 5, 0, 0, 0, 6, 0, 0, 0, 0];

      const decode = (bytes) =>
        binary_to_term(Bitstring.fromBytes([131, ...bytes]));

      const assertRaises = (bytes) =>
        assertBoxedError(
          () => decode(bytes),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );

      it("gives back what the encoder wrote", () => {
        const term = Type.tuple([
          ERTS.INIT_PID,
          Type.port(clientNode, [5, clientCreation]),
          ERTS.uniqueReference(),
          Type.pid(clientNode, [1, 2, 3]),
          Type.pid("n", [1, 2, 3]),
          Type.port("n", [5, 3]),
          Type.reference("n", 3, [1, 2]),
          Type.map([[atomA, Type.list([integer1, Type.bitstring("abc")])]]),
        ]);

        const bytes = Erlang["_encode_external_term/2"](term, {local: true});
        const result = binary_to_term(Bitstring.fromBytes(bytes));

        assertBoxedStrictEqual(result, term);
      });

      it("reads an omitted node in every identifier format", () => {
        assert.deepStrictEqual(
          decode(local([103, 106, 0, 0, 0, 5, 0, 0, 0, 6, 0])),
          ownPid,
        );

        assert.deepStrictEqual(decode(local(ownPidBytes)), ownPid);

        const port = Type.port(clientNode, [5, clientCreation]);

        assert.deepStrictEqual(decode(local([102, 106, 0, 0, 0, 5, 0])), port);

        assert.deepStrictEqual(
          decode(local([89, 106, 0, 0, 0, 5, 0, 0, 0, 0])),
          port,
        );

        assert.deepStrictEqual(
          decode(local([120, 106, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 0])),
          port,
        );

        const reference = Type.reference(clientNode, clientCreation, [7, 0, 0]);

        assert.deepStrictEqual(
          decode(local([101, 106, 0, 0, 0, 7, 0])),
          reference,
        );

        assert.deepStrictEqual(
          decode(local([114, 0, 1, 106, 0, 0, 0, 0, 7])),
          reference,
        );

        assert.deepStrictEqual(
          decode(local([90, 0, 1, 106, 0, 0, 0, 0, 0, 0, 0, 7])),
          reference,
        );
      });

      it("ignores the creation when the node is omitted", () => {
        assert.deepStrictEqual(
          decode(local([88, 106, 0, 0, 0, 5, 0, 0, 0, 6, 0, 0, 0, 9])),
          ownPid,
        );
      });

      it("raises ArgumentError for a creation over 3 in an old format when the node is omitted", () => {
        assertRaises(local([103, 106, 0, 0, 0, 5, 0, 0, 0, 6, 4]));
      });

      it("raises ArgumentError for a too large ID when the node is omitted", () => {
        // PID ID=2^28, port ID=2^60
        assertRaises(local([88, 106, 16, 0, 0, 0, 0, 0, 0, 6, 0, 0, 0, 0]));

        assertRaises(local([120, 106, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]));
      });

      it("ignores trailing bytes", () => {
        assert.deepStrictEqual(decode([...local(ownPidBytes), 1, 2]), ownPid);
      });

      it("nested in a tuple, with terms around it", () => {
        const result = decode([
          ...[104, 4, 97, 1],
          ...local(ownPidBytes),
          ...local(ownPidBytes),
          ...[97, 2],
        ]);

        assertBoxedStrictEqual(
          result,
          Type.tuple([integer1, ownPid, ownPid, integer2]),
        );
      });

      it("as a map key and value and a list's tail", () => {
        assertBoxedStrictEqual(
          decode([116, 0, 0, 0, 1, ...local(ownPidBytes), ...local([97, 1])]),
          Type.map([[ownPid, integer1]]),
        );

        // LIST_EXT of 1 item, with STRING_EXT [2] as the tail
        assertBoxedStrictEqual(
          decode([108, 0, 0, 0, 1, 97, 1, ...local([107, 0, 1, 2])]),
          Type.list([integer1, integer2]),
        );
      });

      it("inside compressed data, with bytes after it", () => {
        const payload = Uint8Array.from([...local(ownPidBytes), 9]);
        const stream = Erlang_Zlib["_deflate/2"](payload, 6);

        const result = decode([80, 0, 0, 0, payload.length, ...stream]);

        assert.deepStrictEqual(result, ownPid);
      });

      // OTP keeps track of one local form at a time.
      it("doesn't check the hash of a local form that holds another one", () => {
        const result = decode(local([104, 1, ...local(ownPidBytes)], 1));

        assertBoxedStrictEqual(result, Type.tuple([ownPid]));
      });

      it("nested more deeply than the JS stack allows", () => {
        // Only the innermost hash is checked, so the outer ones can be 0
        const opening = Array(DEEP_NESTING).fill([121, 0, 0, 0, 0]);

        assert.deepStrictEqual(
          decode([opening, local([97, 1])].flat(2)),
          integer1,
        );
      });

      it("raises ArgumentError for an omitted node after a nested local form", () => {
        assertRaises(local([104, 2, ...local(ownPidBytes), ...ownPidBytes]));
      });

      it("raises ArgumentError for a wrong hash", () => {
        assertRaises(local(ownPidBytes, 1));
        assertRaises([104, 1, ...local(ownPidBytes, 1)]);
      });

      it("raises ArgumentError when any byte of the hash or the term changed", () => {
        const bytes = local(ownPidBytes);

        for (let i = 1; i < bytes.length; i++) {
          assertRaises(bytes.with(i, bytes[i] ^ 1));
        }
      });

      it("raises ArgumentError for a term another page load encoded", () => {
        const bytes = local(ownPidBytes);
        const seed = ERTS.localTermHashSeed;

        ERTS.localTermHashSeed = seed ^ 1;

        try {
          assertRaises(bytes);
        } finally {
          ERTS.localTermHashSeed = seed;
        }
      });

      it("raises ArgumentError for a term the BEAM encoded", () => {
        const seed = ERTS.localTermHashSeed;
        ERTS.localTermHashSeed = 0;

        // :erlang.term_to_binary(5, [:local]) on one node of OTP 29.2
        try {
          assertRaises([121, 219, 85, 54, 131, 97, 5]);
        } finally {
          ERTS.localTermHashSeed = seed;
        }
      });

      it("raises ArgumentError for an omitted node outside a local form", () => {
        assertRaises(ownPidBytes);
        assertRaises([104, 2, ...local(ownPidBytes), ...ownPidBytes]);
      });

      it("raises ArgumentError where only an atom is accepted", () => {
        const atom = local([119, 1, 120]);

        // PID node, then module and function of a capture, then field name of a native record
        assertRaises([88, ...atom, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0, 1]);
        assertRaises([113, ...atom, 119, 1, 120, 97, 0]);
        assertRaises([113, 119, 1, 120, ...atom, 97, 0]);

        assertRaises([
          ...[67, 0, 0, 0, 1, 0, 119, 1, 120, 119, 1, 120],
          ...atom,
          ...[97, 1],
        ]);
      });

      it("raises ArgumentError for a truncated local form", () => {
        assertRaises([121]);
        assertRaises([121, 0, 0]);
        assertRaises([121, 0, 0, 0, 0]);
      });

      it("raises ArgumentError for compressed data inside a local form", () => {
        assertRaises(local([80, 0, 0, 0, 2]));
      });
    });

    describe("error handling", () => {
      it("raises ArgumentError if argument is not a binary", () => {
        assertBoxedError(
          () => binary_to_term(Type.atom("test")),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if argument is a non-binary bitstring", () => {
        const bits = Bitstring.fromBits([1, 0, 1]);

        assertBoxedError(
          () => binary_to_term(bits),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a binary"),
        );
      });

      it("raises ArgumentError if binary has invalid version byte", () => {
        const binary = Bitstring.fromBytes([130, 97, 42]); // Wrong version

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError if binary is truncated", () => {
        const binary = Bitstring.fromBytes([131]); // Only version byte

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("ignores trailing bytes after a valid term", () => {
        // term_to_binary(42) is <<131, 97, 42>>. OTP decodes the prefix and
        // silently discards any tail: only binary_to_term/2 with :used
        // surfaces how many bytes were actually consumed.
        const binary = Bitstring.fromBytes([131, 97, 42, 99, 99, 99]);

        const result = binary_to_term(binary);

        assertBoxedStrictEqual(result, Type.integer(42));
      });

      it("raises ArgumentError for unsupported ETF tag (tag 50)", () => {
        // Tag 50 is not a valid ETF tag
        const binary = Bitstring.fromBytes([131, 50]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });

      it("raises ArgumentError for FUN_EXT (legacy anonymous fun, tag 117)", () => {
        // Well-formed FUN_EXT: NumFree=0, Pid + Module + Index + Uniq.
        // OTP itself stopped decoding FUN_EXT in OTP 23, so both runtimes
        // reject it; this test pins down the shared behaviour.
        const binary = Bitstring.fromBytes([
          131, 117, 0, 0, 0, 0, 103, 119, 13, 110, 111, 110, 111, 100, 101, 64,
          110, 111, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0, 0, 1, 0, 119, 1, 109,
          97, 0, 97, 0,
        ]);

        assertBoxedError(
          () => binary_to_term(binary),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid external representation of a term"),
        );
      });
    });
  });

  describe("bit_size/1", () => {
    const bit_size = Erlang["bit_size/1"];

    it("bitstring", () => {
      const myBitstring = Type.bitstring([
        Type.bitstringSegment(Type.integer(2), {
          type: "integer",
          size: Type.integer(7),
        }),
      ]);

      const result = bit_size(myBitstring);

      assert.deepStrictEqual(result, Type.integer(7));
    });

    it("not bitstring", () => {
      const myAtom = Type.atom("abc");

      assertBoxedError(
        () => bit_size(myAtom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a bitstring"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["bit_size/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bit_size", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("bnot/1", () => {
    const testedFun = Erlang["bnot/1"];

    it("positive integer", () => {
      // 2 = 0b00000010, -3 = 0b11111101
      const result = testedFun(integer2);

      assert.deepStrictEqual(result, Type.integer(-3));
    });

    it("zero", () => {
      // 0 = 0b00000000, -1 = 0b11111111
      const result = testedFun(integer0);

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("negative integer", () => {
      // -3 = 0b11111101, 2 = 0b00000010
      const result = testedFun(Type.integer(-3));

      assert.deepStrictEqual(result, integer2);
    });

    it("argument above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(Type.integer(9_007_199_254_740_992n));

      assert.deepStrictEqual(result, Type.integer(-9_007_199_254_740_993n));
    });

    it("argument below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      const result = testedFun(Type.integer(-9_007_199_254_740_992n));

      assert.deepStrictEqual(result, Type.integer(9_007_199_254_740_991n));
    });

    it("result crossing JS Number.MIN_SAFE_INTEGER", () => {
      // bnot Number.MAX_SAFE_INTEGER == -(2 ** 53)
      const result = testedFun(Type.integer(2 ** 53 - 1));

      assert.deepStrictEqual(result, Type.integer(-(2n ** 53n)));
    });

    // Added to the operand, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const integer = Type.integer(2n ** 4_194_240n - 2n);

      const result = testedFun(integer);

      assert.deepStrictEqual(Erlang["+/2"](result, integer), Type.integer(-1));
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      assertBoxedError(
        () => testedFun(max),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(float2),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bnot(2.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.float(2.0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bnot", Type.list([Type.float(2.0)])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      let caught;

      try {
        testedFun(max);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;

      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame(
        "bnot",
        null,
      );

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(Interpreter.isStrictlyEqual(arityOrArgs, Type.list([max])));
    });
  });

  describe("bor/2", () => {
    const bor = Erlang["bor/2"];

    it("both arguments are positive", () => {
      // 4 = 0b00000100, 3 = 0b00000011, 7 = 0b00000111
      assert.deepStrictEqual(
        bor(Type.integer(4), Type.integer(3)),
        Type.integer(7),
      );
    });

    it("both arguments are zero", () => {
      // 0 = 0b00000000
      assert.deepStrictEqual(
        bor(Type.integer(0), Type.integer(0)),
        Type.integer(0),
      );
    });

    it("left argument is zero", () => {
      // 0 = 0b00000000, 8 = 0b00001000
      assert.deepStrictEqual(
        bor(Type.integer(0), Type.integer(8)),
        Type.integer(8),
      );
    });

    it("right argument is zero", () => {
      // 4 = 0b00000100, 0 = 0b00000000
      assert.deepStrictEqual(
        bor(Type.integer(4), Type.integer(0)),
        Type.integer(4),
      );
    });

    it("left argument is negative", () => {
      // -4 = 0b11111100, 3 = 0b00000011, -1 = 0b11111111
      assert.deepStrictEqual(
        bor(Type.integer(-4), Type.integer(3)),
        Type.integer(-1),
      );
    });

    it("right argument is negative", () => {
      // 4 = 0b00000100, -3 = 0b11111101
      assert.deepStrictEqual(
        bor(Type.integer(4), Type.integer(-3)),
        Type.integer(-3),
      );
    });

    it("both arguments are negative", () => {
      // -4 = 0b11111100, -3 = 0b11111101
      assert.deepStrictEqual(
        bor(Type.integer(-4), Type.integer(-3)),
        Type.integer(-3),
      );
    });

    it("arguments above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      //   805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      //   457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      // 1_116_320_821_920_915_325 = 0b111101111101111101111101111101111101111101111101111101111101
      const left = Type.integer(805_215_019_090_496_300n);
      const right = Type.integer(457_508_533_574_145_625n);
      const expected = Type.integer(1_116_320_821_920_915_325n);
      const result = bor(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      // -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      // -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      //  -36_600_682_685_931_651 = 0b1111111101111101111101111101111101111101111101111101111101111101
      const left = Type.integer(-347_706_485_516_350_676n);
      const right = Type.integer(-695_412_971_032_701_351n);
      const expected = Type.integer(-36_600_682_685_931_651n);
      const result = bor(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments crossing JS Number.MAX_SAFE_INTEGER", () => {
      // 2 ** 52 bor (2 ** 52 - 1) == Number.MAX_SAFE_INTEGER, 2 ** 53 bor -1 == -1
      assert.deepStrictEqual(
        bor(Type.integer(2 ** 52), Type.integer(2 ** 52 - 1)),
        Type.integer(2 ** 53 - 1),
      );

      assert.deepStrictEqual(
        bor(Type.integer(2n ** 53n), Type.integer(-1)),
        Type.integer(-1),
      );
    });

    it("raises ArithmeticError if the first argument is not an integer", () => {
      assertBoxedError(
        () => bor(float1, integer2),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bor(1.0, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is not an integer", () => {
      assertBoxedError(
        () => bor(integer1, float2),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bor(1, 2.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        bor(Type.float(1.0), Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bor", Type.list([Type.float(1.0), Type.integer(2)])),
      ]);
    });
  });

  describe("bsl/2", () => {
    const testedFun = Erlang["bsl/2"];

    it("common usage", () => {
      // 1 = 0b00000001, 16 = 0b00010000
      assert.deepStrictEqual(
        testedFun(Type.integer(1), Type.integer(4)),
        Type.integer(16),
      );
    });

    it("zero shift", () => {
      // 247 = 0b11110111
      assert.deepStrictEqual(
        testedFun(Type.integer(247), Type.integer(0)),
        Type.integer(247),
      );
    });

    it("shift right via negative shift", () => {
      // 16 = 0b00010000, 8 = 0b00001000
      assert.deepStrictEqual(
        testedFun(Type.integer(16), Type.integer(-1)),
        Type.integer(8),
      );
    });

    it("negative integer left shift", () => {
      // -2 = 0b11111110, -4 = 0b11111100
      assert.deepStrictEqual(
        testedFun(Type.integer(-2), Type.integer(1)),
        Type.integer(-4),
      );
    });

    it("large shift for positive integer", () => {
      // 1 << 64 = 18_446_744_073_709_551_616
      assert.deepStrictEqual(
        testedFun(Type.integer(1), Type.integer(64)),
        Type.integer(18_446_744_073_709_551_616n),
      );
    });

    it("large shift for negative integer", () => {
      // -1 << 64 = -18_446_744_073_709_551_616
      assert.deepStrictEqual(
        testedFun(Type.integer(-1), Type.integer(64)),
        Type.integer(-18_446_744_073_709_551_616n),
      );
    });

    it("above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      //  9_007_199_254_740_992 = 0b100000000000000000000000000000000000000000000000000000
      // 18_014_398_509_481_984 = 0b1000000000000000000000000000000000000000000000000000000
      assert.deepStrictEqual(
        testedFun(Type.integer(9_007_199_254_740_992n), Type.integer(1)),
        Type.integer(18_014_398_509_481_984n),
      );
    });

    it("below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      //  -9_007_199_254_740_992 = 0b1111111111100000000000000000000000000000000000000000000000000000
      // -18_014_398_509_481_984 = 0b1111111111000000000000000000000000000000000000000000000000000000
      assert.deepStrictEqual(
        testedFun(Type.integer(-9_007_199_254_740_992n), Type.integer(1)),
        Type.integer(-18_014_398_509_481_984n),
      );
    });

    it("result crossing JS Number.MAX_SAFE_INTEGER", () => {
      // 2 ** 52 + 1 bsl 1 == 2 ** 53 + 2
      const result = testedFun(Type.integer(2 ** 52 + 1), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(2n ** 53n + 2n));
    });

    // Shifted back, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const result = testedFun(Type.integer(1), Type.integer(4_194_239));

      assert.deepStrictEqual(
        testedFun(result, Type.integer(-4_194_239)),
        Type.integer(1),
      );
    });

    it("zero with a huge shift", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(0), Type.integer(2n ** 64n)),
        Type.integer(0),
      );
    });

    it("-1 with a huge negative shift", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-1), Type.integer(-(2n ** 64n))),
        Type.integer(-1),
      );
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.integer(4_194_240)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises SystemLimitError if the shift is huge", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.integer(2n ** 64n)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bsl(1.0, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.float(2.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bsl(1, 2.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.float(1.0), Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bsl", Type.list([Type.float(1.0), Type.integer(2)])),
      ]);
    });

    it("error frame carries args and error_info if the result is too large", () => {
      let caught;

      try {
        testedFun(Type.integer(1), Type.integer(2n ** 64n));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "bsl",
          Type.list([Type.integer(1), Type.integer(2n ** 64n)]),
        ),
      ]);
    });
  });

  describe("bsr/2", () => {
    const testedFun = Erlang["bsr/2"];

    it("common usage", () => {
      // 16 = 0b00010000, 8 = 0b00001000
      assert.deepStrictEqual(
        testedFun(Type.integer(16), Type.integer(1)),
        Type.integer(8),
      );
    });

    it("zero shift", () => {
      // 247 = 0b11110111
      assert.deepStrictEqual(
        testedFun(Type.integer(247), Type.integer(0)),
        Type.integer(247),
      );
    });

    it("shift left via negative shift", () => {
      // 1 = 0b00000001, 16 = 0b00010000
      assert.deepStrictEqual(
        testedFun(Type.integer(1), Type.integer(-4)),
        Type.integer(16),
      );
    });

    it("negative keeps sign bit", () => {
      // -16 = 0b11110000, -8 = 0b11111000
      assert.deepStrictEqual(
        testedFun(Type.integer(-16), Type.integer(1)),
        Type.integer(-8),
      );
    });

    it("shift beyond size for positive integer", () => {
      // 255 = 0b1111111, 0 = 0b00000000
      assert.deepStrictEqual(
        testedFun(Type.integer(255), Type.integer(9)),
        Type.integer(0),
      );
    });

    it("shift beyond size for negative integer", () => {
      // -127 = 0b10000001, -1 = 0b11111111
      assert.deepStrictEqual(
        testedFun(Type.integer(-127), Type.integer(8)),
        Type.integer(-1),
      );
    });

    it("above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      // 18_014_398_509_481_984 = 0b1000000000000000000000000000000000000000000000000000000
      //  9_007_199_254_740_992 = 0b100000000000000000000000000000000000000000000000000000
      assert.deepStrictEqual(
        testedFun(Type.integer(18_014_398_509_481_984n), Type.integer(1)),
        Type.integer(9_007_199_254_740_992n),
      );
    });

    it("below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      // -18_014_398_509_481_984 = 0b1111111111000000000000000000000000000000000000000000000000000000
      //  -9_007_199_254_740_992 = 0b1111111111100000000000000000000000000000000000000000000000000000
      assert.deepStrictEqual(
        testedFun(Type.integer(-18_014_398_509_481_984n), Type.integer(1)),
        Type.integer(-9_007_199_254_740_992n),
      );
    });

    it("result crossing JS Number.MAX_SAFE_INTEGER", () => {
      // 2 ** 53 bsr 1 == 2 ** 52
      const result = testedFun(Type.integer(2n ** 53n), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(2 ** 52));
    });

    // Shifted back, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const result = testedFun(Type.integer(1), Type.integer(-4_194_239));

      assert.deepStrictEqual(
        testedFun(result, Type.integer(4_194_239)),
        Type.integer(1),
      );
    });

    it("zero with a huge negative shift", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(0), Type.integer(-(2n ** 64n))),
        Type.integer(0),
      );
    });

    it("-1 with a huge shift", () => {
      assert.deepStrictEqual(
        testedFun(Type.integer(-1), Type.integer(2n ** 64n)),
        Type.integer(-1),
      );
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.integer(-4_194_240)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises SystemLimitError if the negative shift is huge", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.integer(-(2n ** 64n))),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(Type.float(1.0), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bsr(1.0, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(Type.integer(1), Type.float(2.0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bsr(1, 2.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.float(1.0), Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bsr", Type.list([Type.float(1.0), Type.integer(2)])),
      ]);
    });

    it("error frame carries args and error_info if the result is too large", () => {
      let caught;

      try {
        testedFun(Type.integer(1), Type.integer(-(2n ** 64n)));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "bsr",
          Type.list([Type.integer(1), Type.integer(-(2n ** 64n))]),
        ),
      ]);
    });
  });

  describe("bxor/2", () => {
    const testedFun = Erlang["bxor/2"];

    it("valid arguments", () => {
      // 5 = 0b00000101, 3 = 0b00000011, 6 = 0b00000110
      const result = testedFun(integer5, integer3);

      assert.deepStrictEqual(result, Type.integer(6));
    });

    it("both arguments are zero", () => {
      // 0 = 0b00000000
      const result = testedFun(integer0, integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("left argument is zero", () => {
      // 0 = 0b00000000, 5 = 0b00000101
      const result = testedFun(integer0, integer5);

      assert.deepStrictEqual(result, integer5);
    });

    it("right argument is zero", () => {
      // 5 = 0b00000101, 0 = 0b00000000
      const result = testedFun(integer5, integer0);

      assert.deepStrictEqual(result, integer5);
    });

    it("same values result in zero", () => {
      // 5 = 0b00000101, 0 = 0b00000000
      const result = testedFun(integer5, integer5);

      assert.deepStrictEqual(result, integer0);
    });

    it("left argument is negative", () => {
      // -5 = 0b11111011, 5 = 0b00000101, -2 = 0b11111110
      const left = Type.integer(-5);
      const result = testedFun(left, integer5);

      assert.deepStrictEqual(result, Type.integer(-2));
    });

    it("right argument is negative", () => {
      // 5 = 0b00000101, -5 = 0b11111011, -2 = 0b11111110
      const right = Type.integer(-5);
      const result = testedFun(integer5, right);

      assert.deepStrictEqual(result, Type.integer(-2));
    });

    it("both arguments are negative", () => {
      // -5 = 0b11111011, -3 = 0b11111101, 6 = 0b00000110
      const left = Type.integer(-5);
      const right = Type.integer(-3);
      const result = testedFun(left, right);

      assert.deepStrictEqual(result, Type.integer(6));
    });

    it("arguments above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      // 805_215_019_090_496_300 = 0b101100101100101100101100101100101100101100101100101100101100
      // 457_508_533_574_145_625 = 0b011001011001011001011001011001011001011001011001011001011001
      // 969_918_091_177_188_725 = 0b110101110101110101110101110101110101110101110101110101110101
      const left = Type.integer(805_215_019_090_496_300n);
      const right = Type.integer(457_508_533_574_145_625n);
      const expected = Type.integer(969_918_091_177_188_725n);
      const result = testedFun(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments below JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      // -347_706_485_516_350_676 = 0b1111101100101100101100101100101100101100101100101100101100101100
      // -695_412_971_032_701_351 = 0b1111011001011001011001011001011001011001011001011001011001011001
      //  969_918_091_177_188_725 = 0b0000110101110101110101110101110101110101110101110101110101110101
      const left = Type.integer(-347_706_485_516_350_676n);
      const right = Type.integer(-695_412_971_032_701_351n);
      const expected = Type.integer(969_918_091_177_188_725n);
      const result = testedFun(left, right);

      assert.deepStrictEqual(result, expected);
    });

    it("arguments crossing JS Number.MIN_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER bxor -1 == -(2 ** 53)
      const result = testedFun(Type.integer(2 ** 53 - 1), Type.integer(-1));

      assert.deepStrictEqual(result, Type.integer(-(2n ** 53n)));
    });

    // Added to the operand, so a failure doesn't print a million-digit integer.
    it("result just below the integer size limit", () => {
      const integer = Type.integer(2n ** 4_194_240n - 2n);

      const result = testedFun(integer, Type.integer(-1));

      assert.deepStrictEqual(Erlang["+/2"](result, integer), Type.integer(-1));
    });

    it("raises SystemLimitError if the result is at the integer size limit", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      assertBoxedError(
        () => testedFun(max, Type.integer(-1)),
        "SystemLimitError",
        "a system limit has been reached",
      );
    });

    it("raises ArithmeticError if the first argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(float5, integer3),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bxor(5.0, 3)",
      );
    });

    it("raises ArithmeticError if the second argument is not an integer", () => {
      assertBoxedError(
        () => testedFun(integer5, float3),
        "ArithmeticError",
        "bad argument in arithmetic expression: Bitwise.bxor(5, 3.0)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.float(5.0), Type.integer(3));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("bxor", Type.list([Type.float(5.0), Type.integer(3)])),
      ]);
    });

    // Compared inside isTrue, so a failure doesn't print a million-digit integer.
    it("error frame carries args and error_info if the result is too large", () => {
      const max = Type.integer(2n ** 4_194_240n - 1n);

      let caught;

      try {
        testedFun(max, Type.integer(-1));
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace.length, 1);

      const [{arityOrArgs, ...frame}] = caught.stacktrace;

      const {arityOrArgs: _args, ...expectedFrame} = ertsErrorFrame(
        "bxor",
        null,
      );

      assert.deepStrictEqual(frame, expectedFrame);

      assert.isTrue(
        Interpreter.isStrictlyEqual(
          arityOrArgs,
          Type.list([max, Type.integer(-1)]),
        ),
      );
    });
  });

  describe("byte_size/1", () => {
    const byte_size = Erlang["byte_size/1"];

    it("empty bitstring", () => {
      const bitstring = Type.bitstring("");
      const result = byte_size(bitstring);

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("binary bitstring", () => {
      const bitstring = Type.bitstring("abc");
      const result = byte_size(bitstring);

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("non-binary bitstring", () => {
      const bitstring = Type.bitstring([1, 0, 1, 0, 1, 0, 1, 0, 1, 0, 1, 0]);
      const result = byte_size(bitstring);

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("part of a text-backed binary starting off a byte boundary", () => {
      const bitstring = Bitstring.takeChunk(Type.bitstring("abc"), 4, 16);
      const result = byte_size(bitstring);

      assert.deepStrictEqual(result, Type.integer(2));
    });

    it("not bitstring", () => {
      const atom = Type.atom("abc");

      assertBoxedError(
        () => byte_size(atom),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a bitstring"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["byte_size/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("byte_size", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("cancel_timer/1", () => {
    const cancel_timer = Erlang["cancel_timer/1"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function startTimer(dest = ERTS.INIT_PID) {
      return Erlang["send_after/3"](Type.integer(100), dest, message);
    }

    it("returns the milliseconds left and stops the timer", () => {
      const ref = startTimer();
      clock.tick(40);

      assert.deepStrictEqual(cancel_timer(ref), Type.integer(60));
      assert.strictEqual(clock.countTimers(), 0);

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("stops a timer set by start_timer", () => {
      const ref = Erlang["start_timer/3"](
        Type.integer(100),
        ERTS.INIT_PID,
        message,
      );

      assert.deepStrictEqual(cancel_timer(ref), Type.integer(100));

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("leaves the other timers running", () => {
      const ref1 = startTimer();
      const ref2 = startTimer();

      cancel_timer(ref1);

      assert.strictEqual(Scheduler.readTimer(ref2), 100);
    });

    it("stops a timer set by another process", () => {
      let ref;

      Scheduler.spawn(() => {
        ref = startTimer();
        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(cancel_timer(ref), Type.integer(100));
    });

    it("returns 0 if the time has passed but the message isn't sent yet", () => {
      const ref = Erlang["send_after/3"](integer0, ERTS.INIT_PID, message);

      assert.deepStrictEqual(cancel_timer(ref), integer0);

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("returns false if the timer has fired", () => {
      const ref = startTimer();
      clock.tick(101);

      assertBoxedFalse(cancel_timer(ref));
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("returns false if the timer is already cancelled", () => {
      const ref = startTimer();
      cancel_timer(ref);

      assertBoxedFalse(cancel_timer(ref));
    });

    it("returns false if the timer's process has ended", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      const ref = startTimer(process.pid);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      assertBoxedFalse(cancel_timer(ref));
    });

    it("returns false if the reference was never a timer", () => {
      assertBoxedFalse(cancel_timer(Erlang["make_ref/0"]()));
    });

    it("returns false if the reference is of another node", () => {
      assertBoxedFalse(
        cancel_timer(Type.reference("my_node@my_host", 1, [3, 2, 1])),
      );
    });

    it("raises ArgumentError if the argument is not a reference", () => {
      assertBoxedError(
        () => cancel_timer(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("error frame carries args and error_info without a cause", () => {
      assert.deepStrictEqual(catchError(() => cancel_timer(atomA)).stacktrace, [
        ertsErrorFrame("cancel_timer", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace("cancel_timer", [atomA], "_stop_or_read_timer", 3);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [Erlang["make_ref/0"](), atomA]) {
        assert.throw(
          () => cancel_timer(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("cancel_timer/2", () => {
    const cancel_timer = Erlang["cancel_timer/2"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function startTimer(dest = ERTS.INIT_PID) {
      return Erlang["send_after/3"](Type.integer(100), dest, message);
    }

    // Builds the options from [name, boolean] pairs.
    function buildOptions(...pairs) {
      return Type.keywordList(
        pairs.map(([name, value]) => [Type.atom(name), Type.boolean(value)]),
      );
    }

    function buildReply(ref, result) {
      return Type.tuple([Type.atom("cancel_timer"), ref, result]);
    }

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => cancel_timer(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );
    }

    it("returns the milliseconds left and stops the timer if there are no options", () => {
      const ref = startTimer();

      assert.deepStrictEqual(cancel_timer(ref, Type.list()), Type.integer(100));

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("returns false if there are no options and no active timer", () => {
      assertBoxedFalse(cancel_timer(Erlang["make_ref/0"](), Type.list()));
    });

    it("returns the milliseconds left with {async, false} and {info, true}", () => {
      const options = buildOptions(["async", false], ["info", true]);

      assert.deepStrictEqual(
        cancel_timer(startTimer(), options),
        Type.integer(100),
      );
    });

    it("returns ok with {info, false}, and stops the timer", () => {
      const options = buildOptions(["info", false]);

      assert.deepStrictEqual(
        cancel_timer(startTimer(), options),
        Type.atom("ok"),
      );

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("returns ok with {info, false} if there is no active timer", () => {
      assert.deepStrictEqual(
        cancel_timer(Erlang["make_ref/0"](), buildOptions(["info", false])),
        Type.atom("ok"),
      );
    });

    it("returns ok and sends the milliseconds left with {async, true}", () => {
      const ref = startTimer();

      assert.deepStrictEqual(
        cancel_timer(ref, buildOptions(["async", true])),
        Type.atom("ok"),
      );

      clock.tick(200);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        buildReply(ref, Type.integer(100)),
      ]);
    });

    it("returns ok and sends false with {async, true} if there is no active timer", () => {
      const ref = Erlang["make_ref/0"]();

      assert.deepStrictEqual(
        cancel_timer(ref, buildOptions(["async", true])),
        Type.atom("ok"),
      );

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        buildReply(ref, Type.boolean(false)),
      ]);
    });

    it("sends the {async, true} reply to the caller, not to the timer's process", () => {
      const ref = startTimer();

      const process = Scheduler.spawn(() => {
        cancel_timer(ref, buildOptions(["async", true]));
        return Scheduler.pause(() => null);
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(process.mailbox, [
        buildReply(ref, Type.integer(100)),
      ]);

      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("sends no reply with both {async, true} and {info, false}", () => {
      const options = buildOptions(["async", true], ["info", false]);

      assert.deepStrictEqual(
        cancel_timer(startTimer(), options),
        Type.atom("ok"),
      );

      clock.tick(200);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("uses the last one if an option is repeated", () => {
      const lastSync = buildOptions(["async", true], ["async", false]);
      const lastInfo = buildOptions(["info", false], ["info", true]);
      const lastAsync = buildOptions(["async", false], ["async", true]);
      const lastNoInfo = buildOptions(["info", true], ["info", false]);

      for (const options of [lastSync, lastInfo]) {
        assert.deepStrictEqual(
          cancel_timer(startTimer(), options),
          Type.integer(100),
        );
      }

      for (const options of [lastAsync, lastNoInfo]) {
        assert.deepStrictEqual(
          cancel_timer(startTimer(), options),
          Type.atom("ok"),
        );
      }
    });

    it("raises ArgumentError if the first argument is not a reference", () => {
      assertInvalid([atomA, Type.list()], [[1, "not a reference"]]);
    });

    it("raises ArgumentError if the options are not a list", () => {
      const ref = startTimer();

      assertInvalid([ref, atomA], [[2, "not a list"]]);
      assert.strictEqual(Scheduler.readTimer(ref), 100);
    });

    it("raises ArgumentError if the options are not a proper list", () => {
      const options = Type.improperList([
        Type.tuple([Type.atom("async"), Type.boolean(true)]),
        atomX,
      ]);

      assertInvalid([startTimer(), options], [[2, "not a proper list"]]);
    });

    it("raises ArgumentError if an option is invalid", () => {
      const async = Type.atom("async");
      const yes = Type.boolean(true);
      const ref = startTimer();

      for (const option of [
        async,
        Type.tuple([async]),
        Type.tuple([async, integer1]),
        Type.tuple([Type.atom("info"), Type.nil()]),
        Type.tuple([async, yes, yes]),
        Type.tuple([Type.atom("abs"), yes]),
        Type.tuple([Type.bitstring("async"), yes]),
      ]) {
        assertInvalid(
          [ref, Type.list([Type.tuple([async, yes]), option])],
          [[2, "invalid option in list"]],
        );
      }

      assert.strictEqual(Scheduler.readTimer(ref), 100);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertInvalid(
        [atomA, atomB],
        [
          [1, "not a reference"],
          [2, "not a list"],
        ],
      );
    });

    it("raises ArgumentError that doesn't report an invalid option next to an invalid reference", () => {
      assertInvalid([atomA, Type.list([atomB])], [[1, "not a reference"]]);
    });

    it("error frame carries args and error_info without a cause", () => {
      const args = [atomA, Type.list([atomB])];

      assert.deepStrictEqual(
        catchError(() => cancel_timer(...args)).stacktrace,
        [ertsErrorFrame("cancel_timer", Type.list(args))],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [Erlang["make_ref/0"](), Type.list()],
        [atomA, atomB],
      ]) {
        assert.throw(
          () => cancel_timer(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("ceil/1", () => {
    const testedFun = Erlang["ceil/1"];

    it("rounds positive float with fractional part up", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, integer2);
    });

    it("rounds negative float with fractional part up toward zero", () => {
      const result = testedFun(Type.float(-1.23));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps positive float without fractional part unchanged", () => {
      const result = testedFun(Type.float(1.0));

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative float without fractional part unchanged", () => {
      const result = testedFun(Type.float(-1.0));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps signed negative zero float unchanged", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps signed positive zero float unchanged", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps unsigned zero float unchanged", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps positive integer unchanged", () => {
      const result = testedFun(integer1);

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative integer unchanged", () => {
      const integer = Type.integer(-1);
      const result = testedFun(integer);

      assert.deepStrictEqual(result, integer);
    });

    it("keeps zero integer unchanged", () => {
      const result = testedFun(integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["ceil/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("ceil", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("date/0", () => {
    const date = Erlang["date/0"];

    it("returns a 3-tuple", () => {
      const result = date();

      assert.isTrue(Type.isTuple(result));
      assert.equal(Type.tupleSize(result), 3);

      for (const element of Type.tupleToArray(result)) {
        assert.isTrue(Type.isInteger(element));
      }
    });

    it("matches localtime/0", () => {
      const localtime = Erlang["localtime/0"];

      let before, result, after;

      // Repeated when the second changes between the calls
      do {
        before = localtime();
        result = date();
        after = localtime();
      } while (!Interpreter.isStrictlyEqual(before, after));

      assertBoxedStrictEqual(result, Type.tupleGet(before, 0));
    });

    describe("client-only behaviour", () => {
      const withClock = (nanoseconds, timeZone, fun) => {
        const originalSystemTime = Erlang_Os["system_time/0"];
        const originalTimeZone = process.env.TZ;

        try {
          Erlang_Os["system_time/0"] = () => Type.integer(nanoseconds);
          process.env.TZ = timeZone;

          return fun();
        } finally {
          Erlang_Os["system_time/0"] = originalSystemTime;

          if (originalTimeZone === undefined) {
            delete process.env.TZ;
          } else {
            process.env.TZ = originalTimeZone;
          }
        }
      };

      it("returns the local date when it equals the UTC date", () => {
        const result = withClock(
          1_700_000_000_123_456_789n,
          "Europe/Warsaw",
          date,
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(2023), Type.integer(11), Type.integer(14)]),
        );
      });

      it("returns the local date when it differs from the UTC date", () => {
        const result = withClock(
          1_700_000_000_123_456_789n,
          "Asia/Kolkata",
          date,
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(2023), Type.integer(11), Type.integer(15)]),
        );
      });
    });
  });

  describe("delete_element/2", () => {
    const delete_element = Erlang["delete_element/2"];

    it("deletes the only item from a single-item tuple", () => {
      const result = delete_element(
        Type.integer(1),
        Type.tuple([Type.integer(5)]),
      );

      assert.deepStrictEqual(result, Type.tuple([]));
    });

    it("deletes the first item from a tuple with multiple items", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      const result = delete_element(Type.integer(1), tuple);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(6), Type.integer(7)]),
      );
    });

    it("deletes a middle item from a tuple with multiple items", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      const result = delete_element(Type.integer(2), tuple);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(5), Type.integer(7)]),
      );
    });

    it("deletes the last item from a tuple with multiple items", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      const result = delete_element(Type.integer(3), tuple);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.integer(5), Type.integer(6)]),
      );
    });

    it("raises ArgumentError if the first argument is not an integer", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      assertBoxedError(
        () => delete_element(Type.atom("abc"), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is not a tuple", () => {
      assertBoxedError(
        () => delete_element(Type.integer(1), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the given index is greater than the number of elements in the tuple", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      assertBoxedError(
        () => delete_element(Type.integer(10), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the given index is 0", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      assertBoxedError(
        () => delete_element(Type.integer(0), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the given index is negative", () => {
      const tuple = Type.tuple([
        Type.integer(5),
        Type.integer(6),
        Type.integer(7),
      ]);

      assertBoxedError(
        () => delete_element(Type.integer(-1), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["delete_element/2"](Type.atom("a"), Type.atom("b"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "delete_element",
          Type.list([Type.atom("a"), Type.atom("b")]),
        ),
      ]);
    });
  });

  describe("demonitor/1", () => {
    const demonitor = Erlang["demonitor/1"];
    const monitor = Erlang["monitor/2"];
    const processAtom = Type.atom("process");
    const reason = Type.atom("my_reason");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    function spawnWaiting() {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      return process;
    }

    const mailbox = () => Scheduler.current().mailbox;

    it("takes away a monitor that hasn't fired, so it never fires", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      assert.deepStrictEqual(demonitor(ref), Type.boolean(true));
      assert.strictEqual(Scheduler.current().monitors.size, 0);
      assert.strictEqual(process.monitoredBy.size, 0);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), []);
    });

    it("returns true and leaves the DOWN message after the monitor fired", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(demonitor(ref), Type.boolean(true));

      assert.deepStrictEqual(mailbox(), [
        Type.tuple([Type.atom("DOWN"), ref, processAtom, process.pid, reason]),
      ]);
    });

    it("returns true for a reference of no monitor, also of the client's node from another creation", () => {
      for (const ref of [
        ERTS.uniqueReference(),
        Type.reference(ERTS.nodeTable.CLIENT_NODE, 7, [3, 2, 1]),
      ]) {
        assert.deepStrictEqual(demonitor(ref), Type.boolean(true));
      }
    });

    it("leaves a monitor of another process with the reference", () => {
      const target = spawnWaiting();
      let ref = null;

      const owner = Scheduler.spawn(() => {
        ref = monitor(processAtom, target.pid);
        return Scheduler.pause(() => null);
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(demonitor(ref), Type.boolean(true));
      assert.strictEqual(owner.monitors.size, 1);
      assert.strictEqual(target.monitoredBy.size, 1);
    });

    it("raises ArgumentError if the argument is not a reference, or is one of another node", () => {
      for (const ref of [atomA, Type.reference("a@host", 1, [3, 2, 1])]) {
        assertBoxedError(
          () => demonitor(ref),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a reference"),
        );
      }
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => demonitor(atomA)).stacktrace, [
        ertsErrorFrame("demonitor", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace("demonitor", [atomA], "_demonitor", 2);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const ref of [ERTS.uniqueReference(), atomA]) {
        assert.throw(
          () => demonitor(ref),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("demonitor/2", () => {
    const demonitor = Erlang["demonitor/2"];
    const monitor = Erlang["monitor/2"];
    const flush = Type.atom("flush");
    const info = Type.atom("info");
    const processAtom = Type.atom("process");
    const reason = Type.atom("my_reason");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    function spawnWaiting() {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      return process;
    }

    const downMessage = (ref, pid) =>
      Type.tuple([Type.atom("DOWN"), ref, processAtom, pid, reason]);

    const madeUpMessage = (ref) =>
      Type.tuple([
        Type.atom("z"),
        ref,
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

    // The live messages, since taking out the first one only moves the mailbox's head.
    const mailbox = () => {
      const process = Scheduler.current();
      return process.mailbox.slice(process.mailboxHead);
    };

    // Gives a monitor that has fired, with its DOWN message in the caller's mailbox.
    function firedMonitor() {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);
      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      return {ref, pid: process.pid};
    }

    it("takes away a monitor that hasn't fired, like demonitor/1, with no options", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      assert.deepStrictEqual(demonitor(ref, Type.list()), Type.boolean(true));
      assert.strictEqual(process.monitoredBy.size, 0);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), []);
    });

    it("with info, returns true if it took the monitor away", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      assert.deepStrictEqual(
        demonitor(ref, Type.list([info])),
        Type.boolean(true),
      );

      assert.strictEqual(process.monitoredBy.size, 0);
    });

    it("with info, returns false after the monitor fired, and leaves the DOWN message", () => {
      const {ref, pid} = firedMonitor();

      assert.deepStrictEqual(
        demonitor(ref, Type.list([info])),
        Type.boolean(false),
      );

      assert.deepStrictEqual(mailbox(), [downMessage(ref, pid)]);
    });

    it("with info, returns false for a reference of no monitor and for a monitor of the caller on itself", () => {
      const selfRef = monitor(processAtom, ERTS.INIT_PID);

      for (const ref of [ERTS.uniqueReference(), selfRef]) {
        assert.deepStrictEqual(
          demonitor(ref, Type.list([info])),
          Type.boolean(false),
        );
      }
    });

    it("with info, takes away a monitor of the time offset", () => {
      const ref = monitor(Type.atom("time_offset"), Type.atom("clock_service"));

      assert.deepStrictEqual(
        demonitor(ref, Type.list([info])),
        Type.boolean(true),
      );

      assert.deepStrictEqual(
        demonitor(ref, Type.list([info])),
        Type.boolean(false),
      );
    });

    it("with flush, takes out the first 5-tuple with the reference after the monitor fired", () => {
      const {ref} = firedMonitor();
      const other = Type.tuple([atomA, ERTS.uniqueReference()]);

      Scheduler.send(ERTS.INIT_PID, other);
      Scheduler.send(ERTS.INIT_PID, madeUpMessage(ref));

      assert.deepStrictEqual(
        demonitor(ref, Type.list([flush])),
        Type.boolean(true),
      );

      assert.deepStrictEqual(mailbox(), [other, madeUpMessage(ref)]);
    });

    it("with flush, takes out only the first 5-tuple with the reference", () => {
      const ref = ERTS.uniqueReference();

      Scheduler.send(ERTS.INIT_PID, madeUpMessage(ref));
      Scheduler.send(ERTS.INIT_PID, madeUpMessage(ref));

      assert.deepStrictEqual(
        demonitor(ref, Type.list([flush])),
        Type.boolean(true),
      );

      assert.deepStrictEqual(mailbox(), [madeUpMessage(ref)]);
    });

    it("with flush, takes nothing out when it took the monitor away", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      Scheduler.send(ERTS.INIT_PID, madeUpMessage(ref));

      assert.deepStrictEqual(
        demonitor(ref, Type.list([flush])),
        Type.boolean(true),
      );

      assert.deepStrictEqual(mailbox(), [madeUpMessage(ref)]);
    });

    it("with flush and info, returns false and takes the DOWN message out after the monitor fired", () => {
      const {ref} = firedMonitor();

      assert.deepStrictEqual(
        demonitor(ref, Type.list([flush, info])),
        Type.boolean(false),
      );

      assert.deepStrictEqual(mailbox(), []);
    });

    it("takes repeated options", () => {
      assert.deepStrictEqual(
        demonitor(ERTS.uniqueReference(), Type.list([info, info, flush])),
        Type.boolean(false),
      );
    });

    it("works in a spawned process", () => {
      const target = spawnWaiting();
      let result = null;

      const owner = Scheduler.spawn(() => {
        const ref = monitor(processAtom, target.pid);
        result = demonitor(ref, Type.list([info]));

        return Scheduler.pause(() => null);
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(result, Type.boolean(true));
      assert.strictEqual(owner.monitors.size, 0);
      assert.strictEqual(target.monitoredBy.size, 0);
    });

    it("raises ArgumentError if the first argument is not a reference", () => {
      assertBoxedError(
        () => demonitor(atomA, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("raises ArgumentError if the reference is of another node", () => {
      assertBoxedError(
        () =>
          demonitor(Type.reference("a@host", 1, [3, 2, 1]), Type.list([info])),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("raises ArgumentError if the options are not a list", () => {
      assertBoxedError(
        () => demonitor(ERTS.uniqueReference(), info),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a list"),
      );
    });

    it("raises ArgumentError if the options are not a proper list", () => {
      assertBoxedError(
        () =>
          demonitor(ERTS.uniqueReference(), Type.improperList([info, flush])),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a proper list"),
      );
    });

    it("raises ArgumentError if an option is invalid, and takes no monitor away", () => {
      const process = spawnWaiting();
      const ref = monitor(processAtom, process.pid);

      for (const option of [
        atomA,
        Type.tuple([info, Type.boolean(true)]),
        Type.bitstring("info"),
      ]) {
        assertBoxedError(
          () => demonitor(ref, Type.list([info, option])),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      }

      assert.strictEqual(process.monitoredBy.size, 1);
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertBoxedError(
        () => demonitor(atomA, Type.atom("b")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a reference"],
          [2, "not a list"],
        ]),
      );
    });

    it("raises ArgumentError that doesn't report an invalid option next to an invalid reference", () => {
      assertBoxedError(
        () => demonitor(atomA, Type.list([Type.atom("b")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [atomA, Type.list()];

      assert.deepStrictEqual(catchError(() => demonitor(...args)).stacktrace, [
        ertsErrorFrame("demonitor", Type.list(args)),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const ref of [ERTS.uniqueReference(), atomA]) {
        assert.throw(
          () => demonitor(ref, Type.list()),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("dist_ctrl_get_data/1", () => {
    const dist_ctrl_get_data = Erlang["dist_ctrl_get_data/1"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_ctrl_get_data(handle),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_get_data(integer1),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_get_data(handle);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("dist_ctrl_get_data", Type.list([handle])),
      ]);
    });
  });

  describe("dist_ctrl_get_data_notification/1", () => {
    const dist_ctrl_get_data_notification =
      Erlang["dist_ctrl_get_data_notification/1"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_ctrl_get_data_notification(handle),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_get_data_notification(integer1),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_get_data_notification(handle);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("dist_ctrl_get_data_notification", Type.list([handle])),
      ]);
    });
  });

  describe("dist_ctrl_get_opt/2", () => {
    const dist_ctrl_get_opt = Erlang["dist_ctrl_get_opt/2"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_ctrl_get_opt(handle, Type.atom("get_size")),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_get_opt(integer1, integer2),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_get_opt(handle, Type.atom("get_size"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "dist_ctrl_get_opt",
          Type.list([handle, Type.atom("get_size")]),
        ),
      ]);
    });
  });

  describe("dist_ctrl_input_handler/2", () => {
    const dist_ctrl_input_handler = Erlang["dist_ctrl_input_handler/2"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_ctrl_input_handler(handle, pid1),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_input_handler(integer1, integer2),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_input_handler(handle, pid1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("dist_ctrl_input_handler", Type.list([handle, pid1])),
      ]);
    });
  });

  describe("dist_ctrl_put_data/2", () => {
    const dist_ctrl_put_data = Erlang["dist_ctrl_put_data/2"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_ctrl_put_data(handle, Type.bitstring("abc")),
        "ArgumentError",
        "argument error",
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_put_data(integer1, integer2),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_put_data(handle, Type.bitstring("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "dist_ctrl_put_data",
          Type.list([handle, Type.bitstring("abc")]),
        ),
      ]);
    });
  });

  describe("dist_ctrl_set_opt/3", () => {
    const dist_ctrl_set_opt = Erlang["dist_ctrl_set_opt/3"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () =>
          dist_ctrl_set_opt(handle, Type.atom("get_size"), Type.boolean(true)),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_ctrl_set_opt(integer1, integer2, integer3),
        "ErlangError",
        buildErlangErrorMsg(":notsup"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_ctrl_set_opt(handle, Type.atom("get_size"), Type.boolean(true));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "dist_ctrl_set_opt",
          Type.list([handle, Type.atom("get_size"), Type.boolean(true)]),
        ),
      ]);
    });
  });

  describe("dist_get_stat/1", () => {
    const dist_get_stat = Erlang["dist_get_stat/1"];

    const handle = Type.reference(
      ERTS.nodeTable.CLIENT_NODE,
      ERTS.nodeTable.clientCreation,
      [1, 2, 3],
    );

    it("plausible args", () => {
      assertBoxedError(
        () => dist_get_stat(handle),
        "ArgumentError",
        "argument error",
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => dist_get_stat(integer1),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        dist_get_stat(handle);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("dist_get_stat", Type.list([handle])),
      ]);
    });
  });

  describe("div/2", () => {
    const testedFun = Erlang["div/2"];

    it("divides positive integers", () => {
      const result = testedFun(Type.integer(10), Type.integer(3));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("divides negative dividend by positive divisor", () => {
      const result = testedFun(Type.integer(-10), Type.integer(3));

      assert.deepStrictEqual(result, Type.integer(-3));
    });

    it("divides positive dividend by negative divisor", () => {
      const result = testedFun(Type.integer(10), Type.integer(-3));

      assert.deepStrictEqual(result, Type.integer(-3));
    });

    it("divides negative integers", () => {
      const result = testedFun(Type.integer(-10), Type.integer(-3));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("divides evenly", () => {
      const result = testedFun(Type.integer(12), Type.integer(4));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("divides a big integer into the safe range", () => {
      const result = testedFun(Type.integer(2n ** 54n), Type.integer(4));

      assert.deepStrictEqual(result, Type.integer(2n ** 52n));
    });

    it("divides the max safe integer exactly", () => {
      const result = testedFun(Type.integer(2 ** 53 - 1), Type.integer(2));

      assert.deepStrictEqual(result, Type.integer(2n ** 52n - 1n));
    });

    it("truncates toward zero for positive result", () => {
      const result = testedFun(Type.integer(7), Type.integer(2));

      assert.deepStrictEqual(result, Type.integer(3));
    });

    it("truncates toward zero for negative result", () => {
      const result = testedFun(Type.integer(-7), Type.integer(2));

      assert.deepStrictEqual(result, Type.integer(-3));
    });

    it("divides by 1", () => {
      const result = testedFun(Type.integer(42), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(42));
    });

    it("divides by -1", () => {
      const result = testedFun(Type.integer(42), Type.integer(-1));

      assert.deepStrictEqual(result, Type.integer(-42));
    });

    it("divides 0 by non-zero", () => {
      const result = testedFun(Type.integer(0), Type.integer(5));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("divides an integer above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(
        Type.integer(9_007_199_254_740_993n),
        Type.integer(3),
      );

      assert.deepStrictEqual(result, Type.integer(3_002_399_751_580_331n));
    });

    it("truncates toward zero for a negative integer above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(
        Type.integer(-1_208_925_819_614_629_174_706_176n),
        Type.integer(3),
      );

      assert.deepStrictEqual(
        result,
        Type.integer(-402_975_273_204_876_391_568_725n),
      );
    });

    it("divides by a divisor above JS Number.MAX_SAFE_INTEGER", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(
        Type.integer(1_208_925_819_614_629_174_706_176n),
        Type.integer(1_152_921_504_606_846_977n),
      );

      assert.deepStrictEqual(result, Type.integer(1_048_575));
    });

    it("returns 0 when an integer above JS Number.MAX_SAFE_INTEGER is divided by a larger one", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(
        Type.integer(9_007_199_254_740_995n),
        Type.integer(9_007_199_254_740_996n),
      );

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("divides integers above the float range", () => {
      const result = testedFun(
        Type.integer(2n ** 2000n),
        Type.integer(2n ** 1990n),
      );

      assert.deepStrictEqual(result, Type.integer(1024));
    });

    it("raises ArithmeticError when dividing by zero", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.integer(0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: div(5, 0)",
      );
    });

    it("raises ArithmeticError if the first argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.float(5.5), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: div(5.5, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.float(2.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression: div(5, 2.5)",
      );
    });

    it("raises ArithmeticError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc"), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: div(:abc, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression: div(5, :abc)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.integer(5), Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("div", Type.list([Type.integer(5), Type.integer(0)])),
      ]);
    });
  });

  describe("element/2", () => {
    const element = Erlang["element/2"];

    const tuple = Type.tuple([
      Type.integer(5),
      Type.integer(6),
      Type.integer(7),
    ]);

    it("returns the element at the one-based index in the tuple", () => {
      const result = element(Type.integer(2), tuple);
      assert.deepStrictEqual(result, Type.integer(6));
    });

    it("raises ArgumentError if the first argument is not an integer", () => {
      assertBoxedError(
        () => element(Type.atom("abc"), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is not a tuple", () => {
      assertBoxedError(
        () => element(Type.integer(1), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the given index is greater than the number of elements in the tuple", () => {
      assertBoxedError(
        () => element(Type.integer(10), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the given index is smaller than 1", () => {
      assertBoxedError(
        () => element(Type.integer(0), tuple),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["element/2"](Type.atom("a"), Type.atom("b"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("element", Type.list([Type.atom("a"), Type.atom("b")])),
      ]);
    });
  });

  describe("erase/0", () => {
    const erase = Erlang["erase/0"];
    const get = Erlang["get/0"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns an empty list for an empty dictionary", () => {
      assert.deepStrictEqual(erase(), Type.list());
    });

    it("returns the key-value pairs and empties the dictionary", () => {
      put(atomB, integer2);
      put(atomA, integer1);

      assert.deepStrictEqual(
        Erlang_Lists["sort/1"](erase()),
        Type.list([
          Type.tuple([atomA, integer1]),
          Type.tuple([atomB, integer2]),
        ]),
      );
      assert.deepStrictEqual(get(), Type.list());
    });

    it("leaves the dictionary usable", () => {
      put(atomA, integer1);
      erase();
      put(atomB, integer2);

      assert.deepStrictEqual(get(), Type.list([Type.tuple([atomB, integer2])]));
    });

    it("leaves the dictionary of another process as it was", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = erase();
          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.list());
      assert.deepStrictEqual(get(), Type.list([Type.tuple([atomA, integer1])]));
    });
  });

  describe("erase/1", () => {
    const erase = Erlang["erase/1"];
    const get = Erlang["get/1"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns :undefined for a missing key, leaving the others", () => {
      put(atomA, integer1);

      assert.deepStrictEqual(erase(atomB), Type.atom("undefined"));
      assert.deepStrictEqual(get(atomA), integer1);
    });

    it("removes the key and returns its value", () => {
      put(atomA, integer1);
      put(atomB, integer2);

      assert.deepStrictEqual(erase(atomA), integer1);
      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
      assert.deepStrictEqual(get(atomB), integer2);
    });

    it("returns a stored nil", () => {
      put(atomA, Type.nil());

      assert.deepStrictEqual(erase(atomA), Type.nil());
      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
    });

    it("returns a stored :undefined", () => {
      put(atomA, Type.atom("undefined"));

      assert.deepStrictEqual(erase(atomA), Type.atom("undefined"));
      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
    });

    it("returns the last value of an overwritten key", () => {
      put(atomA, integer1);
      put(atomA, integer2);

      assert.deepStrictEqual(erase(atomA), integer2);
      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
    });

    it("treats 1 and 1.0 as different keys", () => {
      put(integer1, atomA);

      assert.deepStrictEqual(erase(float1), Type.atom("undefined"));
      assert.deepStrictEqual(erase(integer1), atomA);
    });

    it("removes a compound key", () => {
      const buildKey = () => Type.tuple([atomA, Type.list([integer1, float2])]);

      put(buildKey(), integer3);

      assert.deepStrictEqual(erase(buildKey()), integer3);
      assert.deepStrictEqual(get(buildKey()), Type.atom("undefined"));
    });

    it("leaves the key in the dictionary of another process", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = erase(atomA);
          return result;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.atom("undefined"));
      assert.deepStrictEqual(get(atomA), integer1);
    });
  });

  describe("error/1", () => {
    const error = Erlang["error/1"];

    beforeEach(() => {
      CallStack.reset();
    });

    it("raises the given reason", () => {
      const reason = Type.errorStruct("RuntimeError", "my message");

      assertBoxedError(() => error(reason), "RuntimeError", "my message");
    });

    it("normalizes a bare reason into an exception struct", () => {
      const reason = Type.atom("badarg");

      let caught;

      try {
        error(reason);
      } catch (e) {
        caught = e;
      }

      assert.instanceOf(caught, HologramBoxedError);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, reason);
      assert.isTrue(Type.isStruct(caught.struct));
    });

    it("keeps the caller's arity on the raising frame", () => {
      CallStack.push(buildCallerFrame());

      let caught;

      try {
        error(Type.atom("my_reason"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    // Client-only test with no Elixir consistency twin - the raiser is an extra
    // argument that only compiled code passes.
    it("names the raising frame after the raiser when the call stack is empty", () => {
      let caught;

      try {
        error(Type.atom("my_reason"), ["my_module", "my_fun", 2]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildRaiserFrame()]);
    });
  });

  describe("error/2", () => {
    const error = Erlang["error/2"];

    beforeEach(() => {
      CallStack.reset();
    });

    it("raises the given reason", () => {
      const reason = Type.errorStruct("RuntimeError", "my message");
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      assertBoxedError(() => error(reason, args), "RuntimeError", "my message");
    });

    it("replaces the caller's arity with the given args on the raising frame", () => {
      CallStack.push(buildCallerFrame());
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      let caught;

      try {
        error(Type.atom("my_reason"), args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildCallerFrame(), arityOrArgs: args},
      ]);
    });

    // Client-only test with no Elixir consistency twin - the raiser is an extra
    // argument that only compiled code passes.
    it("names the raising frame after the raiser when the call stack is empty", () => {
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      let caught;

      try {
        error(Type.atom("my_reason"), args, ["my_module", "my_fun", 2]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildRaiserFrame(), arityOrArgs: args},
      ]);
    });
  });

  describe("error/3", () => {
    const error = Erlang["error/3"];

    const emptyOptions = Type.list();
    const noArgs = Type.atom("none");

    beforeEach(() => {
      CallStack.reset();
    });

    it("raises the given reason", () => {
      const reason = Type.errorStruct("RuntimeError", "my message");
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      assertBoxedError(
        () => error(reason, args, emptyOptions),
        "RuntimeError",
        "my message",
      );
    });

    it("copies the caller frame into the raising frame", () => {
      const callerFrame = buildCallerFrame();
      CallStack.push(callerFrame);

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
      assert.notStrictEqual(caught.stacktrace[0], callerFrame);
    });

    it("replaces the caller's arity with args given as a proper list", () => {
      const callerFrame = buildCallerFrame();
      CallStack.push(callerFrame);

      const args = Type.list([Type.integer(1), Type.integer(2)]);

      let caught;

      try {
        error(Type.atom("my_reason"), args, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildCallerFrame(), arityOrArgs: args},
      ]);

      // The caller's live frame is not mutated.
      assert.equal(callerFrame.arityOrArgs, 2);
    });

    it("replaces the caller's arity with args given as an improper list", () => {
      CallStack.push(buildCallerFrame());
      const args = Type.improperList([Type.integer(1), Type.integer(2)]);

      let caught;

      try {
        error(Type.atom("my_reason"), args, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildCallerFrame(), arityOrArgs: args},
      ]);
    });

    it("keeps the caller's arity when args is not a list", () => {
      CallStack.push(buildCallerFrame());

      let caught;

      try {
        error(Type.atom("my_reason"), Type.atom("my_args"), emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    it("attaches error_info from options to the raising frame", () => {
      CallStack.push(buildCallerFrame());

      const errorInfo = Type.map([
        [Type.atom("module"), Type.atom("my_format_module")],
      ]);

      const options = Type.list([
        Type.tuple([Type.atom("error_info"), errorInfo]),
      ]);

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildCallerFrame(), errorInfo},
      ]);
    });

    it("ignores options other than error_info", () => {
      CallStack.push(buildCallerFrame());
      const options = Type.list([Type.atom("my_option")]);

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    it("ignores options that are not a list", () => {
      CallStack.push(buildCallerFrame());

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, Type.atom("my_options"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    it("excludes :erlang.error dispatch frames from the trace", () => {
      CallStack.push(buildCallerFrame());

      CallStack.push({
        module: "erlang",
        function: "error",
        arityOrArgs: 3,
        file: null,
        line: null,
        errorInfo: null,
      });

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    it("keeps the frames below the caller in the trace", () => {
      const outerFrame = {
        module: "MyOuterModule",
        function: "my_outer_fun",
        arityOrArgs: 0,
        file: "lib/my_outer_module.ex",
        line: 21,
        errorInfo: null,
      };

      CallStack.push(outerFrame);
      CallStack.push(buildCallerFrame());

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        buildCallerFrame(),
        outerFrame,
      ]);
    });

    it("derives the message from error_info at normalize time", () => {
      const args = Type.list([Type.atom("a"), Type.atom("b")]);

      const errorInfoMap = Type.map([
        [
          Type.atom("module"),
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module3"),
        ],
      ]);

      const options = Type.list([
        Type.tuple([Type.atom("error_info"), errorInfoMap]),
      ]);

      let caught;

      try {
        error(Type.atom("badarg"), args, options);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        caught.struct,
        Type.errorStruct(
          "ArgumentError",
          "errors were found at the given arguments:\n\n  * 2nd argument: not a map\n",
        ),
      );
    });

    it("keeps the reason and the args when args is an improper list and error_info is given", () => {
      CallStack.push(buildCallerFrame());

      const reason = Type.atom("my_reason");
      const args = Type.improperList([Type.integer(1), Type.integer(2)]);
      const errorInfo = Type.map();

      const options = Type.list([
        Type.tuple([Type.atom("error_info"), errorInfo]),
      ]);

      const blameSpy = sinon.spy(Elixir_Exception, "blame/3");

      let caught;

      try {
        error(reason, args, options);
      } catch (e) {
        caught = e;
      } finally {
        blameSpy.restore();
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, reason);

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildCallerFrame(), arityOrArgs: args, errorInfo},
      ]);

      // Exception.blame/3 takes the length of args that aren't an arity,
      // which an improper list doesn't have.
      assert.deepStrictEqual(
        blameSpy.lastCall.args[2],
        Type.list([
          CallStack.boxFrame({
            ...buildCallerFrame(),
            arityOrArgs: 0,
            errorInfo,
          }),
        ]),
      );
    });

    // Client-only test with no Elixir consistency twin - a server stacktrace
    // is never empty, while the client call stack is empty whenever frame
    // tracking is disabled.
    it("attaches a nameless raising frame with arity 0 when the call stack is empty", () => {
      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {
          module: null,
          moduleIsAtom: false,
          function: null,
          arityOrArgs: 0,
          file: null,
          line: null,
          errorInfo: null,
        },
      ]);
    });

    // Client-only test with no Elixir consistency twin - the raiser is an extra
    // argument that only compiled code passes.
    it("names the raising frame after the raiser when the call stack is empty", () => {
      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions, [
          "my_module",
          "my_fun",
          2,
        ]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildRaiserFrame()]);
    });

    // Client-only test with no Elixir consistency twin - the raiser is an extra
    // argument that only compiled code passes.
    it("replaces the raiser's arity with args given as a list", () => {
      const args = Type.list([Type.integer(1), Type.integer(2)]);

      let caught;

      try {
        error(Type.atom("my_reason"), args, emptyOptions, [
          "my_module",
          "my_fun",
          2,
        ]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        {...buildRaiserFrame(), arityOrArgs: args},
      ]);
    });

    // Client-only test with no Elixir consistency twin - the raiser is an extra
    // argument that only compiled code passes.
    it("prefers the caller frame over the raiser", () => {
      CallStack.push(buildCallerFrame());

      let caught;

      try {
        error(Type.atom("my_reason"), noArgs, emptyOptions, [
          "my_module",
          "my_fun",
          2,
        ]);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [buildCallerFrame()]);
    });

    it("leaves a caller that a tail call hid out of the trace", () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);

      const error = raiseWithFrames(() => {
        CallStack.push(buildFrame("my_module", "my_outer_fun"));
        CallStack.push(callerFrame);

        wrapPort("error", 3)(Type.atom("my_reason"), noArgs, emptyOptions);
      });

      assert.deepStrictEqual(
        error.stacktrace.map((frame) => frame.function),
        ["my_outer_fun"],
      );

      assert.isTrue(callerFrame.hidden);
    });

    it("copies whether the caller's module is named by its atom text", () => {
      const caught = raiseWithFrames(() => {
        CallStack.push({...buildCallerFrame(), moduleIsAtom: true});
        error(Type.atom("my_reason"), noArgs, emptyOptions);
      });

      assert.isTrue(caught.stacktrace[0].moduleIsAtom);
    });
  });

  describe("exit/1", () => {
    const exit = Erlang["exit/1"];

    it("exits with the given reason", () => {
      const reason = Type.atom("my_reason");

      let error;

      try {
        exit(reason);
      } catch (e) {
        error = e;
      }

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("exit"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, reason);
    });

    it("leaves out its own frame", () => {
      const callerFrame = buildFrame("my_module", "my_fun");

      const error = raiseWithFrames(() => {
        CallStack.push(callerFrame);
        wrapPort("exit", 1)(Type.atom("my_reason"));
      });

      assert.deepStrictEqual(error.stacktrace, [callerFrame]);
    });

    it("leaves a caller that a tail call hid out of the trace", () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);
      const outerFrame = buildFrame("my_module", "my_outer_fun");

      const error = raiseWithFrames(() => {
        CallStack.push(outerFrame);
        CallStack.push(callerFrame);

        wrapPort("exit", 1)(Type.atom("my_reason"));
      });

      assert.deepStrictEqual(error.stacktrace, [outerFrame]);
      assert.isTrue(callerFrame.hidden);
    });
  });

  describe("exit/2", () => {
    const exit = Erlang["exit/2"];
    const kill = Type.atom("kill");
    const killed = Type.atom("killed");
    const normal = Type.atom("normal");
    const reason = Type.atom("my_reason");
    const remotePid = Type.pid("a@host", [5, 0, 7]);

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    function spawnWaiting(trapExit = false) {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      process.trapExit = trapExit;
      Scheduler.run();

      return process;
    }

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    // Runs fun in a new process, with the process's PID, and returns the process once it ended.
    // reached is true when fun returned.
    function runInProcess(fun) {
      const result = {reached: false};

      result.process = Scheduler.spawn(() => {
        fun(Scheduler.current().pid);
        result.reached = true;

        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      return result;
    }

    function assertExited(process, expectedReason) {
      assert.strictEqual(process.status, "exited");
      assert.deepStrictEqual(process.exitReason, expectedReason);
    }

    const exitMessage = (pid, reason) =>
      Type.tuple([Type.atom("EXIT"), pid, reason]);

    it("ends a process that doesn't trap exits with the reason", () => {
      const process = spawnWaiting();

      assertBoxedTrue(exit(process.pid, reason));
      assertExited(process, reason);
      assert.isNull(Scheduler.lookup(process.pid));
    });

    it("does nothing to a process that doesn't trap exits for normal", () => {
      const process = spawnWaiting();

      assertBoxedTrue(exit(process.pid, normal));
      assert.strictEqual(process.status, "waiting");
      assert.strictEqual(Scheduler.lookup(process.pid), process);
    });

    it("gives a process that traps exits an EXIT message from the caller", () => {
      const process = spawnWaiting(true);

      assertBoxedTrue(exit(process.pid, reason));
      assertBoxedTrue(exit(process.pid, normal));

      assert.deepStrictEqual(process.mailbox, [
        exitMessage(ERTS.INIT_PID, reason),
        exitMessage(ERTS.INIT_PID, normal),
      ]);

      assert.isNull(process.exitReason);
    });

    it("ends a process with killed for kill, also when it traps exits", () => {
      const process = spawnWaiting();
      const trapping = spawnWaiting(true);

      assertBoxedTrue(exit(process.pid, kill));
      assertBoxedTrue(exit(trapping.pid, kill));

      assertExited(process, killed);
      assertExited(trapping, killed);
    });

    it("ends a process that waits in a receive with a timeout, with nothing of it left", () => {
      const clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      try {
        const onTimeout = sinon.spy();

        const process = Scheduler.spawn(
          () => Scheduler.waitForMessage(() => null, 60_000, onTimeout),
          [],
        );

        Scheduler.run();
        assert.strictEqual(clock.countTimers(), 1);

        assertBoxedTrue(exit(process.pid, reason));

        assertExited(process, reason);
        assert.strictEqual(clock.countTimers(), 0);

        clock.tick(120_000);
        Scheduler.run();
        sinon.assert.notCalled(onTimeout);
      } finally {
        Scheduler.reset();
        clock.restore();
      }
    });

    it("ends the processes linked to the one it ends", () => {
      const process = spawnWaiting();
      const linked = spawnWaiting();
      Scheduler.link(process, linked);

      assertBoxedTrue(exit(process.pid, kill));

      assertExited(process, killed);
      assertExited(linked, killed);
    });

    it("ends the caller when it kills a process the caller is linked to", () => {
      const child = spawnWaiting();

      const {process, reached} = runInProcess(() => {
        Scheduler.link(Scheduler.current(), child);
        exit(child.pid, kill);
      });

      assert.isFalse(reached);
      assertExited(child, killed);
      assertExited(process, killed);
    });

    it("ends the caller that sends itself a reason", () => {
      const {process, reached} = runInProcess((self) => exit(self, reason));

      assert.isFalse(reached);
      assertExited(process, reason);
    });

    it("ends the caller that sends itself normal when it doesn't trap exits", () => {
      const {process, reached} = runInProcess((self) => exit(self, normal));

      assert.isFalse(reached);
      assertExited(process, normal);
    });

    it("ends the caller that sends itself kill with killed, also when it traps exits", () => {
      const {process, reached} = runInProcess((self) => {
        Scheduler.current().trapExit = true;
        exit(self, kill);
      });

      assert.isFalse(reached);
      assertExited(process, killed);
    });

    it("gives the caller that traps exits an EXIT message for what it sends itself", () => {
      let mailbox = null;

      const {process, reached} = runInProcess((self) => {
        Scheduler.current().trapExit = true;
        assertBoxedTrue(exit(self, normal));
        assertBoxedTrue(exit(self, reason));
        mailbox = [...Scheduler.current().mailbox];
      });

      assert.isTrue(reached);
      assert.strictEqual(process.status, "done");

      assert.deepStrictEqual(mailbox, [
        exitMessage(process.pid, normal),
        exitMessage(process.pid, reason),
      ]);
    });

    describe("to an alias", () => {
      function aliasOf(process, mode = "explicit_unalias") {
        const ref = ERTS.uniqueReference();
        Scheduler.alias(process, ref, mode, false);

        return ref;
      }

      it("ends a process that doesn't trap exits with the reason, and with killed for kill", () => {
        const process1 = spawnWaiting();
        const process2 = spawnWaiting();

        assertBoxedTrue(exit(aliasOf(process1), reason));
        assertBoxedTrue(exit(aliasOf(process2), kill));

        assertExited(process1, reason);
        assertExited(process2, killed);
      });

      it("does nothing to a process that doesn't trap exits for normal", () => {
        const process = spawnWaiting();

        assertBoxedTrue(exit(aliasOf(process), normal));

        assert.strictEqual(process.status, "waiting");
        assert.deepStrictEqual(process.mailbox, []);
      });

      it("gives a process that traps exits an EXIT message from the caller, but for kill", () => {
        const process = spawnWaiting(true);
        const ref = aliasOf(process);

        assertBoxedTrue(exit(ref, reason));
        assertBoxedTrue(exit(ref, normal));

        assert.deepStrictEqual(process.mailbox, [
          exitMessage(ERTS.INIT_PID, reason),
          exitMessage(ERTS.INIT_PID, normal),
        ]);

        assertBoxedTrue(exit(ref, kill));
        assertExited(process, killed);
      });

      it("ends the caller that sends its own alias a reason or kill", () => {
        for (const [sent, expected] of [
          [reason, reason],
          [kill, killed],
        ]) {
          const {process, reached} = runInProcess(() =>
            exit(aliasOf(Scheduler.current()), sent),
          );

          assert.isFalse(reached);
          assertExited(process, expected);
        }
      });

      it("does nothing to the caller that sends its own alias normal when it doesn't trap exits", () => {
        const {process, reached} = runInProcess(() =>
          assertBoxedTrue(exit(aliasOf(Scheduler.current()), normal)),
        );

        assert.isTrue(reached);
        assert.strictEqual(process.status, "done");
      });

      it("gives the caller that traps exits an EXIT message for what it sends its own alias", () => {
        let mailbox = null;

        const {process, reached} = runInProcess(() => {
          const current = Scheduler.current();
          current.trapExit = true;
          const ref = aliasOf(current);
          assertBoxedTrue(exit(ref, normal));
          assertBoxedTrue(exit(ref, reason));
          mailbox = [...current.mailbox];
        });

        assert.isTrue(reached);

        assert.deepStrictEqual(mailbox, [
          exitMessage(process.pid, normal),
          exitMessage(process.pid, reason),
        ]);
      });

      it("leaves a reply alias, which still takes one message", () => {
        const process = spawnWaiting(true);
        const ref = aliasOf(process, "reply");

        assertBoxedTrue(exit(ref, reason));
        Scheduler.sendToAlias(ref, atomA);
        Scheduler.sendToAlias(ref, atomB);

        assert.deepStrictEqual(process.mailbox, [
          exitMessage(ERTS.INIT_PID, reason),
          atomA,
        ]);
      });

      it("does nothing for an alias that was taken away", () => {
        const process = spawnWaiting();
        const ref = aliasOf(process);
        Scheduler.unalias(process, ref);

        assertBoxedTrue(exit(ref, kill));
        assert.strictEqual(process.status, "waiting");
      });
    });

    // Client-only: the root process can't end, so the call stops with the exit.
    it("throws a ProcessExit outside the loop when the caller sends itself a reason that ends it", () => {
      for (const [sent, expected] of [
        [reason, reason],
        [normal, normal],
        [kill, killed],
      ]) {
        const error = catchError(() => exit(ERTS.INIT_PID, sent));

        assert.instanceOf(error, ProcessExit);
        assert.deepStrictEqual(error.reason, expected);
      }
    });

    it("does nothing for a process that has ended, a PID or a port of the client's node from another creation, a process of another node, a port or a reference that is no alias", () => {
      for (const dest of [
        deadPid(),
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]),
        remotePid,
        closedPort,
        otherCreationPort,
        Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation,
          [3, 2, 1],
        ),
        Type.reference("a@host", 5, [3, 2, 1]),
      ]) {
        assertBoxedTrue(exit(dest, kill));
      }

      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("raises ArgumentError if the destination is not a pid, a port or a reference", () => {
      assertBoxedError(
        () => exit(atomA, reason),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid destination"),
      );
    });

    it("raises ArgumentError if the destination is a port of another node", () => {
      assertBoxedError(
        () => exit(remotePort, reason),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid destination"),
      );
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => exit(atomA, reason)).stacktrace, [
        ertsErrorFrame("exit", Type.list([atomA, reason])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const dest of [ERTS.INIT_PID, atomA]) {
        assert.throw(
          () => exit(dest, reason),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("float/1", () => {
    const float = Erlang["float/1"];

    it("converts integer to float", () => {
      const result = float(integer1);

      assert.deepStrictEqual(result, float1);
    });

    it("is idempotent for float", () => {
      const result = float(float1);

      assert.deepStrictEqual(result, float1);
    });

    it("converts an integer of 2^64 or more the way the BEAM does", () => {
      const n = Type.integer((1n << 120n) + (1n << 67n) + 1n);

      assert.deepStrictEqual(float(n), Type.float(1.3292279957849162e36));
    });

    it("converts an integer of 2^64 or more the way the BEAM does (negative integer)", () => {
      const n = Type.integer(-((1n << 120n) + (1n << 67n) + 1n));

      assert.deepStrictEqual(float(n), Type.float(-1.3292279957849162e36));
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => float(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("raises ArgumentError if a positive integer is too big for a float", () => {
      assertBoxedError(
        () => float(Type.integer(1n << 1100n)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("raises ArgumentError if a negative integer is too big for a float", () => {
      assertBoxedError(
        () => float(Type.integer(-(1n << 1100n))),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("raises ArgumentError if the integer rounds up past the max float", () => {
      assertBoxedError(
        () => float(Type.integer((1n << 1024n) - (1n << 970n))),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    // Boundary check, passes without the overflow fix.
    it("returns the max float if the integer rounds down to it", () => {
      const result = float(Type.integer((1n << 1024n) - (1n << 970n) - 1n));

      assert.deepStrictEqual(result, Type.float(1.7976931348623157e308));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["float/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("float", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("float_to_binary/1", () => {
    const float_to_binary = Erlang["float_to_binary/1"];

    it("formats a float with 20 decimal digits in scientific notation", () => {
      const result = float_to_binary(Type.float(0.1));
      const expected = Type.bitstring("1.00000000000000005551e-01");

      assert.deepStrictEqual(result, expected);
    });

    it("negative zero", () => {
      const result = float_to_binary(Type.float(-0.0));
      const expected = Type.bitstring("-0.00000000000000000000e+00");

      assert.deepStrictEqual(result, expected);
    });

    it("rounds a tie down to an even digit", () => {
      const result = float_to_binary(Type.float(30362806462743.55));
      const expected = Type.bitstring("3.03628064627435507812e+13");

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a float", () => {
      assertBoxedError(
        () => float_to_binary(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a float"),
      );
    });

    it("raises ArgumentError if the argument is an integer", () => {
      assertBoxedError(
        () => float_to_binary(integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a float"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        float_to_binary(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("float_to_binary", Type.list([integer1])),
      ]);
    });
  });

  describe("float_to_binary/2", () => {
    const float_to_binary = Erlang["float_to_binary/2"];

    const inputAbove10 = Type.float(1000 / 3);
    const inputBetween1And10 = Type.float(10 / 3);
    const inputBelow1 = Type.float(1 / 30);

    const input128 = Type.float(128.0);
    const input2 = Type.float(2.0);
    const input05 = Type.float(0.5);
    const input00625 = Type.float(0.0625);

    const positiveZero = Type.float(+0.0);
    const negativeZero = Type.float(-0.0);
    const unsignedZero = Type.float(0.0);

    // default format is equivalent to [{:scientific, 20}]
    describe("default format", () => {
      const opts = Type.list();

      it("input > 10, padding not needed", () => {
        const result = float_to_binary(inputAbove10, opts);
        const expected = Type.bitstring("3.33333333333333314386e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 10, padding needed", () => {
        const result = float_to_binary(input128, opts);
        const expected = Type.bitstring("1.28000000000000000000e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, padding not needed", () => {
        const result = float_to_binary(inputBetween1And10, opts);
        const expected = Type.bitstring("3.33333333333333348136e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, padding needed", () => {
        const result = float_to_binary(input2, opts);
        const expected = Type.bitstring("2.00000000000000000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, padding not needed", () => {
        const result = float_to_binary(inputBelow1, opts);
        const expected = Type.bitstring("3.33333333333333328707e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, padding needed", () => {
        const result = float_to_binary(input00625, opts);
        const expected = Type.bitstring("6.25000000000000000000e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, opts);
        const expected = Type.bitstring("0.00000000000000000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, opts);
        const expected = Type.bitstring("-0.00000000000000000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, opts);
        const expected = Type.bitstring("0.00000000000000000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("input is negative", () => {
        const input = Type.float(-Type.floatToNumber(inputBetween1And10));
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("-3.33333333333333348136e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("tie rounds down to an even digit", () => {
        const result = float_to_binary(Type.float(30362806462743.55), opts);
        const expected = Type.bitstring("3.03628064627435507812e+13");

        assert.deepStrictEqual(result, expected);
      });

      it("smallest subnormal", () => {
        const result = float_to_binary(Type.float(Number.MIN_VALUE), opts);
        const expected = Type.bitstring("4.94065645841246544177e-324");

        assert.deepStrictEqual(result, expected);
      });

      it("largest float", () => {
        const result = float_to_binary(
          Type.float(1.7976931348623157e308),
          opts,
        );
        const expected = Type.bitstring("1.79769313486231570815e+308");

        assert.deepStrictEqual(result, expected);
      });
    });

    describe(":decimals option", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(4)]),
      ]);

      it("input > 10, padding not needed", () => {
        const result = float_to_binary(inputAbove10, opts);
        const expected = Type.bitstring("333.3333");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 10, padding needed", () => {
        const result = float_to_binary(input128, opts);
        const expected = Type.bitstring("128.0000");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, padding not needed", () => {
        const result = float_to_binary(inputBetween1And10, opts);
        const expected = Type.bitstring("3.3333");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, padding needed", () => {
        const result = float_to_binary(input2, opts);
        const expected = Type.bitstring("2.0000");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, padding not needed", () => {
        const result = float_to_binary(inputBelow1, opts);
        const expected = Type.bitstring("0.0333");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, padding needed", () => {
        const result = float_to_binary(input05, opts);
        const expected = Type.bitstring("0.5000");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, opts);
        const expected = Type.bitstring("0.0000");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, opts);
        const expected = Type.bitstring("-0.0000");

        assert.deepStrictEqual(result, expected);
      });

      it("input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, opts);
        const expected = Type.bitstring("0.0000");

        assert.deepStrictEqual(result, expected);
      });

      it("input is negative", () => {
        const input = Type.float(-Type.floatToNumber(inputBetween1And10));
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("-3.3333");

        assert.deepStrictEqual(result, expected);
      });

      it("accepts option value 0 (the min allowed value)", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(0)]),
        ]);

        const result = float_to_binary(Type.float(123.45), opts);
        const expected = Type.bitstring("123");

        assert.deepStrictEqual(result, expected);
      });

      it("accepts option value 253 (the max allowed value)", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(253)]),
        ]);

        const result = float_to_binary(inputBelow1, opts);

        const expected = Type.bitstring(
          "0.033333333333333332870740406406184774823486804962158203125" +
            "0".repeat(196),
        );

        assert.deepStrictEqual(result, expected);
      });

      it("rounds a tie in the scaled fraction away from zero", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(4)]),
        ]);

        const result = float_to_binary(Type.float(4.94475), opts);
        const expected = Type.bitstring("4.9448");

        assert.deepStrictEqual(result, expected);
      });

      it("rounds a tie in the scaled fraction away from zero, negative input", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(4)]),
        ]);

        const result = float_to_binary(Type.float(-4.94475), opts);
        const expected = Type.bitstring("-4.9448");

        assert.deepStrictEqual(result, expected);
      });

      it("carries the rounded fraction into the whole part", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(2)]),
        ]);

        const result = float_to_binary(Type.float(0.995), opts);
        const expected = Type.bitstring("1.00");

        assert.deepStrictEqual(result, expected);
      });

      it("keeps all digits of a fraction above 2^53", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(17)]),
        ]);

        const result = float_to_binary(Type.float(1.981414794921875), opts);
        const expected = Type.bitstring("1.98141479492187504");

        assert.deepStrictEqual(result, expected);
      });

      it("18 decimals (the last option value with the fraction scaled as a float)", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(18)]),
        ]);

        const result = float_to_binary(Type.float(1.1), opts);
        const expected = Type.bitstring("1.100000000000000096");

        assert.deepStrictEqual(result, expected);
      });

      it("19 decimals (the first option value with exact digits), tie rounds to even", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(19)]),
        ]);

        const result = float_to_binary(Type.float(9.5367431640625e-7), opts);
        const expected = Type.bitstring("0.0000009536743164062");

        assert.deepStrictEqual(result, expected);
      });

      it("keeps exact digits past 100 decimals", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(130)]),
        ]);

        const result = float_to_binary(Type.float(1.0e-30), opts);
        const expected = Type.bitstring(
          "0.0000000000000000000000000000010000000000000000833364206075859853509313360268686545023645097835488625154102063086192231367022031918",
        );

        assert.deepStrictEqual(result, expected);
      });

      it("input > 2^53, zero option value", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(0)]),
        ]);

        const result = float_to_binary(Type.float(1.0e22), opts);
        const expected = Type.bitstring("10000000000000000000000");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 2^53, positive option value", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(2)]),
        ]);

        const result = float_to_binary(Type.float(1.0e22), opts);
        const expected = Type.bitstring("10000000000000000000000.00");

        assert.deepStrictEqual(result, expected);
      });

      it("input < -2^53", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(2)]),
        ]);

        const result = float_to_binary(Type.float(-1.0e22), opts);
        const expected = Type.bitstring("-10000000000000000000000.00");

        assert.deepStrictEqual(result, expected);
      });

      it("raises ArgumentError if option is not an integer", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.float(1.23)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });

      it("raises ArgumentError if option is less than zero", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(-1)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });

      it("raises ArgumentError if option is greater than 253", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(254)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });
    });

    describe(":scientific option", () => {
      const optsPositive = Type.list([
        Type.tuple([Type.atom("scientific"), Type.integer(4)]),
      ]);

      const optsZero = Type.list([
        Type.tuple([Type.atom("scientific"), Type.integer(0)]),
      ]);

      const optsNegative = Type.list([
        Type.tuple([Type.atom("scientific"), Type.integer(-4)]),
      ]);

      it("positive option value, input > 10, padding not needed", () => {
        const result = float_to_binary(inputAbove10, optsPositive);
        const expected = Type.bitstring("3.3333e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input > 10, padding needed", () => {
        const result = float_to_binary(input128, optsPositive);
        const expected = Type.bitstring("1.2800e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input between 1 and 10, padding not needed", () => {
        const result = float_to_binary(inputBetween1And10, optsPositive);
        const expected = Type.bitstring("3.3333e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input between 1 and 10, padding needed", () => {
        const result = float_to_binary(input2, optsPositive);
        const expected = Type.bitstring("2.0000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input < 1, padding not needed", () => {
        const result = float_to_binary(inputBelow1, optsPositive);
        const expected = Type.bitstring("3.3333e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input < 1, padding needed", () => {
        const result = float_to_binary(input00625, optsPositive);
        const expected = Type.bitstring("6.2500e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, optsPositive);
        const expected = Type.bitstring("0.0000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, optsPositive);
        const expected = Type.bitstring("-0.0000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, optsPositive);
        const expected = Type.bitstring("0.0000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("positive option value, input is negative", () => {
        const input = Type.float(-Type.floatToNumber(inputBetween1And10));
        const result = float_to_binary(input, optsPositive);
        const expected = Type.bitstring("-3.3333e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, input > 10", () => {
        const result = float_to_binary(inputAbove10, optsZero);
        const expected = Type.bitstring("3e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, input between 1 and 10", () => {
        const result = float_to_binary(inputBetween1And10, optsZero);
        const expected = Type.bitstring("3e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, input < 1", () => {
        const result = float_to_binary(inputBelow1, optsZero);
        const expected = Type.bitstring("3e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, tie rounds down to an even digit", () => {
        const result = float_to_binary(Type.float(2.5), optsZero);
        const expected = Type.bitstring("2e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, tie rounds up to an even digit", () => {
        const result = float_to_binary(Type.float(3.5), optsZero);
        const expected = Type.bitstring("4e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, negative tie rounds to an even digit", () => {
        const result = float_to_binary(Type.float(-2.5), optsZero);
        const expected = Type.bitstring("-2e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, just past a tie rounds up", () => {
        const result = float_to_binary(
          Type.float(2.5000000000000004),
          optsZero,
        );
        const expected = Type.bitstring("3e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("zero option value, rounding carries into the exponent", () => {
        const result = float_to_binary(Type.float(9.5), optsZero);
        const expected = Type.bitstring("1e+01");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input > 10, padding not needed", () => {
        const result = float_to_binary(inputAbove10, optsNegative);
        const expected = Type.bitstring("3.333333e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input > 10, padding needed", () => {
        const result = float_to_binary(input128, optsNegative);
        const expected = Type.bitstring("1.280000e+02");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input between 1 and 10, padding not needed", () => {
        const result = float_to_binary(inputBetween1And10, optsNegative);
        const expected = Type.bitstring("3.333333e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input between 1 and 10, padding needed", () => {
        const result = float_to_binary(input2, optsNegative);
        const expected = Type.bitstring("2.000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input < 1, padding not needed", () => {
        const result = float_to_binary(inputBelow1, optsNegative);
        const expected = Type.bitstring("3.333333e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input < 1, padding needed", () => {
        const result = float_to_binary(input00625, optsNegative);
        const expected = Type.bitstring("6.250000e-02");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, optsNegative);
        const expected = Type.bitstring("0.000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, optsNegative);
        const expected = Type.bitstring("-0.000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, optsNegative);
        const expected = Type.bitstring("0.000000e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("negative option value, input is negative", () => {
        const input = Type.float(-Type.floatToNumber(inputBetween1And10));
        const result = float_to_binary(input, optsNegative);
        const expected = Type.bitstring("-3.333333e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("more than 100 significant digits", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("scientific"), Type.integer(150)]),
        ]);

        const result = float_to_binary(
          Type.float(2.4283683267886632e-83),
          opts,
        );

        const expected = Type.bitstring(
          "2.428368326788663229335374289454063761414819802032413975683925332683929903795137260396954392157193413614040424618835156753033609696922883435212273613175e-83",
        );

        assert.deepStrictEqual(result, expected);
      });

      it("accepts option value 249 (the max allowed value)", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("scientific"), Type.integer(249)]),
        ]);

        const result = float_to_binary(inputBetween1And10, opts);

        const expected = Type.bitstring(
          "3.333333333333333481363069950020872056484222412109375" +
            "0".repeat(198) +
            "e+00",
        );

        assert.deepStrictEqual(result, expected);
      });

      it("raises ArgumentError if option is not an integer", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("scientific"), Type.float(1.23)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });

      it("raises ArgumentError if option is greater than 249", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("scientific"), Type.integer(250)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });
    });

    describe(":short option", () => {
      const opts = Type.list([Type.atom("short")]);

      it("input > 10, infinite", () => {
        const result = float_to_binary(inputAbove10, opts);
        const expected = Type.bitstring("333.3333333333333");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 10, finite", () => {
        const input = Type.float(128.5);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("128.5");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, infinite", () => {
        const result = float_to_binary(inputBetween1And10, opts);
        const expected = Type.bitstring("3.3333333333333335");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, finite", () => {
        const input = Type.float(8.5);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("8.5");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, infinite", () => {
        const result = float_to_binary(inputBelow1, opts);
        const expected = Type.bitstring("0.03333333333333333");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, finite", () => {
        const input = Type.float(0.25);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("0.25");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, opts);
        const expected = Type.bitstring("0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, opts);
        const expected = Type.bitstring("-0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, opts);
        const expected = Type.bitstring("0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input is negative", () => {
        const input = Type.float(-Type.floatToNumber(inputBetween1And10));
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("-3.3333333333333335");

        assert.deepStrictEqual(result, expected);
      });

      it("decimal is shorter than exponential", () => {
        // 0.001: Decimal "0.001" (5 chars) vs Exponential "1.0e-3" (6 chars) → decimal wins
        const input = Type.float(0.001);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("0.001");

        assert.deepStrictEqual(result, expected);
      });

      it("exponential is shorter than decimal", () => {
        // 0.00099: Decimal "0.00099" (7 chars) vs Exponential "9.9e-4" (6 chars) → exponential wins
        const input = Type.float(0.00099);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("9.9e-4");

        assert.deepStrictEqual(result, expected);
      });

      it("tie - decimal wins", () => {
        // 0.0009: Decimal "0.0009" (6 chars) vs Exponential "9.0e-4" (6 chars) → decimal wins tie
        const input = Type.float(0.0009);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("0.0009");

        assert.deepStrictEqual(result, expected);
      });

      it("value at 2^53 boundary uses exponential", () => {
        // 2^53 = 9_007_199_254_740_992
        const input = Type.float(9_007_199_254_740_992.0);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("9.007199254740992e15");

        assert.deepStrictEqual(result, expected);
      });

      it("value below 2^53 boundary uses decimal", () => {
        // 2^53 - 1 = 9_007_199_254_740_991
        const input = Type.float(9_007_199_254_740_991.0);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("9007199254740991.0");

        assert.deepStrictEqual(result, expected);
      });

      it("value at -2^53 boundary uses exponential", () => {
        // -2^53 = -9_007_199_254_740_992
        const input = Type.float(-9_007_199_254_740_992.0);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("-9.007199254740992e15");

        assert.deepStrictEqual(result, expected);
      });

      it("value above -2^53 boundary uses decimal", () => {
        // -2^53 + 1 = -9_007_199_254_740_991
        const input = Type.float(-9_007_199_254_740_991.0);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("-9007199254740991.0");

        assert.deepStrictEqual(result, expected);
      });

      it("large value with a one-digit mantissa", () => {
        const result = float_to_binary(Type.float(1.0e16), opts);
        const expected = Type.bitstring("1.0e16");

        assert.deepStrictEqual(result, expected);
      });

      it("small value with a one-digit mantissa", () => {
        const result = float_to_binary(Type.float(1.0e-7), opts);
        const expected = Type.bitstring("1.0e-7");

        assert.deepStrictEqual(result, expected);
      });

      it("negative small value with a one-digit mantissa", () => {
        const result = float_to_binary(Type.float(-1.0e-7), opts);
        const expected = Type.bitstring("-1.0e-7");

        assert.deepStrictEqual(result, expected);
      });

      it("smallest subnormal", () => {
        const result = float_to_binary(Type.float(Number.MIN_VALUE), opts);
        const expected = Type.bitstring("5.0e-324");

        assert.deepStrictEqual(result, expected);
      });

      it("whole float whose exponential form is shorter", () => {
        const result = float_to_binary(Type.float(1000.0), opts);
        const expected = Type.bitstring("1.0e3");

        assert.deepStrictEqual(result, expected);
      });

      it("whole float with a multi-digit mantissa whose exponential form is shorter", () => {
        const result = float_to_binary(Type.float(12_300.0), opts);
        const expected = Type.bitstring("1.23e4");

        assert.deepStrictEqual(result, expected);
      });

      it("positive-exponent tie stays decimal", () => {
        const result = float_to_binary(Type.float(100.0), opts);
        const expected = Type.bitstring("100.0");

        assert.deepStrictEqual(result, expected);
      });
    });

    it(":compact option by itself is same as default format", () => {
      const optsCompact = Type.list([Type.atom("compact")]);
      const optsDefault = Type.list();

      assert.deepStrictEqual(
        float_to_binary(inputAbove10, optsCompact),
        float_to_binary(inputAbove10, optsDefault),
      );
    });

    describe(":compact + :decimals option", () => {
      const opts = Type.list([
        Type.atom("compact"),
        Type.tuple([Type.atom("decimals"), Type.integer(4)]),
      ]);

      it("input > 10, infinite", () => {
        const result = float_to_binary(inputAbove10, opts);
        const expected = Type.bitstring("333.3333");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 10, finite", () => {
        const input = Type.float(128.5);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("128.5");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, infinite", () => {
        const result = float_to_binary(inputBetween1And10, opts);
        const expected = Type.bitstring("3.3333");

        assert.deepStrictEqual(result, expected);
      });

      it("input between 1 and 10, finite", () => {
        const input = Type.float(8.5);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("8.5");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, infinite", () => {
        const result = float_to_binary(inputBelow1, opts);
        const expected = Type.bitstring("0.0333");

        assert.deepStrictEqual(result, expected);
      });

      it("input < 1, finite", () => {
        const input = Type.float(0.25);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("0.25");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed positive zero", () => {
        const result = float_to_binary(positiveZero, opts);
        const expected = Type.bitstring("0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input is signed negative zero", () => {
        const result = float_to_binary(negativeZero, opts);
        const expected = Type.bitstring("-0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input is unsigned zero", () => {
        const result = float_to_binary(unsignedZero, opts);
        const expected = Type.bitstring("0.0");

        assert.deepStrictEqual(result, expected);
      });

      it("order of options doesn't matter", () => {
        const opts = Type.list([
          Type.tuple([Type.atom("decimals"), Type.integer(4)]),
          Type.atom("compact"),
        ]);

        const input = Type.float(128.5);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("128.5");

        assert.deepStrictEqual(result, expected);
      });

      it("accepts compact option with decimals 0", () => {
        const opts = Type.list([
          Type.atom("compact"),
          Type.tuple([Type.atom("decimals"), Type.integer(0)]),
        ]);

        const result = float_to_binary(Type.float(128.0), opts);
        const expected = Type.bitstring("128");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 2^53", () => {
        const opts = Type.list([
          Type.atom("compact"),
          Type.tuple([Type.atom("decimals"), Type.integer(4)]),
        ]);

        const result = float_to_binary(Type.float(1.0e22), opts);
        const expected = Type.bitstring("10000000000000000000000.0");

        assert.deepStrictEqual(result, expected);
      });

      it("input > 2^53, decimals 0 strips the zeros of the whole part", () => {
        const opts = Type.list([
          Type.atom("compact"),
          Type.tuple([Type.atom("decimals"), Type.integer(0)]),
        ]);

        const result = float_to_binary(Type.float(1.0e22), opts);
        const expected = Type.bitstring("1");

        assert.deepStrictEqual(result, expected);
      });

      it("input <= 2^53, decimals 0 keeps the zeros of the whole part", () => {
        const opts = Type.list([
          Type.atom("compact"),
          Type.tuple([Type.atom("decimals"), Type.integer(0)]),
        ]);

        const result = float_to_binary(Type.float(100.0), opts);
        const expected = Type.bitstring("100");

        assert.deepStrictEqual(result, expected);
      });
    });

    it(":compact option is ignored when used with :scientific option", () => {
      const optsScientific = Type.list([
        Type.tuple([Type.atom("scientific"), Type.integer(4)]),
      ]);

      const optsScientificCompact = Type.list([
        Type.tuple([Type.atom("scientific"), Type.integer(4)]),
        Type.atom("compact"),
      ]);

      const optsCompactScientific = Type.list([
        Type.atom("compact"),
        Type.tuple([Type.atom("scientific"), Type.integer(4)]),
      ]);

      const scientificResult = float_to_binary(inputAbove10, optsScientific);

      assert.deepStrictEqual(
        float_to_binary(inputAbove10, optsScientificCompact),
        scientificResult,
      );

      assert.deepStrictEqual(
        float_to_binary(inputAbove10, optsCompactScientific),
        scientificResult,
      );
    });

    it(":compact option is ignored when used with :short option", () => {
      const optsShort = Type.list([Type.atom("short")]);

      const optsShortCompact = Type.list([
        Type.atom("short"),
        Type.atom("compact"),
      ]);

      const optsCompactShort = Type.list([
        Type.atom("compact"),
        Type.atom("short"),
      ]);

      const shortResult = float_to_binary(inputAbove10, optsShort);

      assert.deepStrictEqual(
        float_to_binary(inputAbove10, optsShortCompact),
        shortResult,
      );

      assert.deepStrictEqual(
        float_to_binary(inputAbove10, optsCompactShort),
        shortResult,
      );
    });

    describe("multiple opts", () => {
      const input = Type.float(7.12);

      const compactOpt = Type.atom("compact");
      const decimalsOpt = Type.tuple([Type.atom("decimals"), Type.integer(4)]);

      const scientificOpt = Type.tuple([
        Type.atom("scientific"),
        Type.integer(3),
      ]);

      const shortOpt = Type.atom("short");

      it("last opt is :scientific", () => {
        const opts = Type.list([decimalsOpt, scientificOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.120e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :scientific followed by :compact", () => {
        const opts = Type.list([decimalsOpt, scientificOpt, compactOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.120e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :scientific preceded by :compact", () => {
        const opts = Type.list([compactOpt, decimalsOpt, scientificOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.120e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :scientific with :compact in the middle", () => {
        const opts = Type.list([decimalsOpt, compactOpt, scientificOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.120e+00");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :decimals", () => {
        const opts = Type.list([shortOpt, decimalsOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.1200");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :decimals followed by :compact", () => {
        const opts = Type.list([scientificOpt, decimalsOpt, compactOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :decimals preceded by :compact", () => {
        const opts = Type.list([compactOpt, scientificOpt, decimalsOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :decimals with :compact in the middle", () => {
        const opts = Type.list([scientificOpt, compactOpt, decimalsOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :short", () => {
        const opts = Type.list([scientificOpt, shortOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :short followed by :compact", () => {
        const opts = Type.list([scientificOpt, shortOpt, compactOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :short preceded by :compact", () => {
        const opts = Type.list([compactOpt, scientificOpt, shortOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });

      it("last opt is :short with :compact in the middle", () => {
        const opts = Type.list([scientificOpt, compactOpt, shortOpt]);
        const result = float_to_binary(input, opts);
        const expected = Type.bitstring("7.12");

        assert.deepStrictEqual(result, expected);
      });
    });

    it("allows result with exactly 255 bytes (boundary condition)", () => {
      // Test boundary: 1.0 with decimals=253 → "1." + 253 zeros = 255 chars (allowed)
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(253)]),
      ]);

      const result = float_to_binary(Type.float(1.0), opts);

      assert.strictEqual(Bitstring.toText(result).length, 255);
      assert.strictEqual(Bitstring.toText(result), "1." + "0".repeat(253));
    });

    it("allows result with exactly 255 bytes, input > 2^53", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(231)]),
      ]);

      const result = float_to_binary(Type.float(1.0e22), opts);

      assert.strictEqual(Bitstring.toText(result).length, 255);

      assert.strictEqual(
        Bitstring.toText(result),
        "10000000000000000000000." + "0".repeat(231),
      );
    });

    it("raises ArgumentError if result exceeds 255-byte buffer limit", () => {
      // Native Erlang enforces a 256-byte buffer limit (result must be < 256) but reports it as
      // "2nd argument: invalid option in list" rather than a clearer error message
      // Test boundary: 10.0 with decimals=253 → "10." + 253 zeros = 256 chars (not allowed)
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(253)]),
      ]);

      assertBoxedError(
        () => float_to_binary(Type.float(10.0), opts),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("raises ArgumentError if result exceeds 255-byte buffer limit, input > 2^53", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(232)]),
      ]);

      assertBoxedError(
        () => float_to_binary(Type.float(1.0e22), opts),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("raises ArgumentError if result exceeds 255-byte buffer limit, max float", () => {
      const opts = Type.list([
        Type.tuple([Type.atom("decimals"), Type.integer(2)]),
      ]);

      assertBoxedError(
        () => float_to_binary(Type.float(1.7976931348623157e308), opts),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("raises ArgumentError if result exceeds 255-byte buffer limit before it's compacted", () => {
      const opts = Type.list([
        Type.atom("compact"),
        Type.tuple([Type.atom("decimals"), Type.integer(253)]),
      ]);

      assertBoxedError(
        () => float_to_binary(Type.float(10.0), opts),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    describe("args type validation", () => {
      it("raises ArgumentError if the first argument is not a float", () => {
        const opts = Type.list([Type.atom("short")]);

        assertBoxedError(
          () => float_to_binary(integer123, opts),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a float"),
        );
      });

      it("raises ArgumentError if the second argument is not a list", () => {
        assertBoxedError(
          () => float_to_binary(inputAbove10, integer123),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a list"),
        );
      });

      it("raises ArgumentError if the second argument is not a proper list", () => {
        const opts = Type.improperList([
          Type.atom("compact"),
          Type.tuple([Type.atom("decimals"), Type.integer(4)]),
        ]);

        assertBoxedError(
          () => float_to_binary(inputAbove10, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a proper list"),
        );
      });

      it("raises ArgumentError if the second argument has invalid option in list", () => {
        assertBoxedError(
          () => float_to_binary(inputAbove10, Type.list([atomAbc])),
          "ArgumentError",
          buildArgumentErrorMsg(2, "invalid option in list"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["float_to_binary/2"](
          Type.float(1.0),
          Type.list([Type.atom("bad")]),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "float_to_binary",
          Type.list([Type.float(1.0), Type.list([Type.atom("bad")])]),
        ),
      ]);
    });
  });

  describe("float_to_list/1", () => {
    const float_to_list = Erlang["float_to_list/1"];

    it("number with a short decimal representation", () => {
      const result = float_to_list(Type.float(1.5));
      const expected = Type.charlist("1.50000000000000000000e+00");

      assert.deepStrictEqual(result, expected);
    });

    it("number without an exact binary representation", () => {
      const result = float_to_list(Type.float(0.1));
      const expected = Type.charlist("1.00000000000000005551e-01");

      assert.deepStrictEqual(result, expected);
    });

    it("number above 1 without an exact binary representation", () => {
      const result = float_to_list(Type.float(3.14));
      const expected = Type.charlist("3.14000000000000012434e+00");

      assert.deepStrictEqual(result, expected);
    });

    it("large number", () => {
      const result = float_to_list(Type.float(1.0e22));
      const expected = Type.charlist("1.00000000000000000000e+22");

      assert.deepStrictEqual(result, expected);
    });

    it("zero", () => {
      const result = float_to_list(Type.float(0.0));
      const expected = Type.charlist("0.00000000000000000000e+00");

      assert.deepStrictEqual(result, expected);
    });

    it("negative zero", () => {
      const result = float_to_list(Type.float(-0.0));
      const expected = Type.charlist("-0.00000000000000000000e+00");

      assert.deepStrictEqual(result, expected);
    });

    it("negative number", () => {
      const result = float_to_list(Type.float(-123.456));
      const expected = Type.charlist("-1.23456000000000003070e+02");

      assert.deepStrictEqual(result, expected);
    });

    it("rounds a tie down to an even digit", () => {
      const result = float_to_list(Type.float(30362806462743.55));
      const expected = Type.charlist("3.03628064627435507812e+13");

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a float", () => {
      assertBoxedError(
        () => float_to_list(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a float"),
      );
    });

    it("raises ArgumentError if the argument is an integer", () => {
      assertBoxedError(
        () => float_to_list(integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a float"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        float_to_list(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("float_to_list", Type.list([integer1])),
      ]);
    });
  });

  // Delegates to float_to_binary/2, only need to test opts passthrough and codepoint conversion
  describe("float_to_list/2", () => {
    const float_to_list = Erlang["float_to_list/2"];

    it("returns a list of character code points", () => {
      const opts = Type.list([Type.atom("short")]);
      const result = float_to_list(Type.float(2.0), opts);

      // [50, 46, 48] == ~c"2.0"
      const expected = Type.list([
        Type.integer(50),
        Type.integer(46),
        Type.integer(48),
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["float_to_list/2"](Type.integer(1), Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "float_to_list",
          Type.list([Type.integer(1), Type.list()]),
        ),
      ]);
    });
  });

  describe("floor/1", () => {
    const testedFun = Erlang["floor/1"];

    it("rounds positive float with fractional part down", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, integer1);
    });

    it("rounds negative float with fractional part down", () => {
      const result = testedFun(Type.float(-1.23));
      const expected = Type.integer(-2);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps positive float without fractional part unchanged", () => {
      const result = testedFun(Type.float(1.0));

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative float without fractional part unchanged", () => {
      const result = testedFun(Type.float(-1.0));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps signed negative zero float unchanged", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps signed positive zero float unchanged", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps unsigned zero float unchanged", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps positive integer unchanged", () => {
      const result = testedFun(integer1);

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative integer unchanged", () => {
      const integer = Type.integer(-1);
      const result = testedFun(integer);

      assert.deepStrictEqual(result, integer);
    });

    it("keeps zero integer unchanged", () => {
      const result = testedFun(integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["floor/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("floor", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("fun_info/2", () => {
    const fun_info = Erlang["fun_info/2"];

    const items = [
      "pid",
      "module",
      "new_index",
      "new_uniq",
      "index",
      "uniq",
      "name",
      "arity",
      "env",
      "type",
    ];

    const assertItems = (fun, expected) => {
      assert.hasAllKeys(expected, items);

      for (const item of items) {
        assertBoxedStrictEqual(
          fun_info(fun, Type.atom(item)),
          Type.tuple([Type.atom(item), expected[item]]),
        );
      }
    };

    const assertExternalItems = (fun, module, name, arity) =>
      assertItems(fun, {
        pid: Type.atom("undefined"),
        module,
        new_index: Type.atom("undefined"),
        new_uniq: Type.atom("undefined"),
        index: Type.atom("undefined"),
        uniq: Type.atom("undefined"),
        name: Type.atom(name),
        arity: Type.integer(arity),
        env: Type.list(),
        type: Type.atom("external"),
      });

    beforeEach(() => {
      ERTS.funSequence.reset();
    });

    it("external function, arity 0", () => {
      const fun = Type.functionCapture(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        "fun_0",
        0,
        [],
        contextFixture(),
      );

      assertExternalItems(
        fun,
        Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1"),
        "fun_0",
        0,
      );
    });

    it("external function, arity 1", () => {
      const fun = Type.functionCapture(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        "fun_1",
        1,
        [],
        contextFixture(),
      );

      assertExternalItems(
        fun,
        Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1"),
        "fun_1",
        1,
      );
    });

    it("external function, arity 2", () => {
      const fun = Type.functionCapture(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        "fun_2",
        2,
        [],
        contextFixture(),
      );

      assertExternalItems(
        fun,
        Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1"),
        "fun_2",
        2,
      );
    });

    it("external function, Erlang module", () => {
      const fun = Type.functionCapture(
        ":erlang",
        "abs",
        1,
        [],
        contextFixture(),
      );

      assertExternalItems(fun, Type.atom("erlang"), "abs", 1);
    });

    it("local function, arity 0, empty env", () => {
      const fun = Type.anonymousFunction(
        0,
        [
          {
            params: (_context) => [],
            guards: [],
            body: (_context) => Type.integer(123),
          },
        ],
        contextFixture({
          module: "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        }),
        "-test fun_info/2 local function, arity 0, empty env/1-fun-0-",
      );

      assertItems(fun, {
        pid: ERTS.INIT_PID,
        module: Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        ),
        new_index: Type.integer(1),
        new_uniq: Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(128),
          }),
        ]),
        index: Type.integer(1),
        uniq: Type.integer(1),
        name: Type.atom(
          "-test fun_info/2 local function, arity 0, empty env/1-fun-0-",
        ),
        arity: Type.integer(0),
        env: Type.list(),
        type: Type.atom("local"),
      });
    });

    it("local function, arity 1, closure reference", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) =>
              Erlang["+/2"](context.vars.x, context.vars.my_var),
          },
        ],
        contextFixture({
          module: "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
          vars: {my_var: Type.integer(123)},
        }),
        "-test fun_info/2 local function, arity 1, closure reference/1-fun-0-",
      );

      assertItems(fun, {
        pid: ERTS.INIT_PID,
        module: Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        ),
        new_index: Type.integer(1),
        new_uniq: Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(128),
          }),
        ]),
        index: Type.integer(1),
        uniq: Type.integer(1),
        name: Type.atom(
          "-test fun_info/2 local function, arity 1, closure reference/1-fun-0-",
        ),
        arity: Type.integer(1),
        env: Type.list([Type.integer(123)]),
        type: Type.atom("local"),
      });
    });

    it("local function, arity 2, multiple closure references", () => {
      const fun = Type.anonymousFunction(
        2,
        [
          {
            params: (_context) => [
              Type.variablePattern("x"),
              Type.variablePattern("y"),
            ],
            guards: [],
            body: (context) =>
              Erlang["+/2"](
                Erlang["+/2"](
                  Erlang["+/2"](context.vars.x, context.vars.y),
                  context.vars.var_a,
                ),
                context.vars.var_b,
              ),
          },
        ],
        contextFixture({
          module: "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
          vars: {var_a: Type.integer(10), var_b: Type.integer(20)},
        }),
        "-test fun_info/2 local function, arity 2, multiple closure references/1-fun-0-",
      );

      assertItems(fun, {
        pid: ERTS.INIT_PID,
        module: Type.alias(
          "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        ),
        new_index: Type.integer(1),
        new_uniq: Type.bitstring([
          Type.bitstringSegment(Type.integer(1), {
            type: "integer",
            size: Type.integer(128),
          }),
        ]),
        index: Type.integer(1),
        uniq: Type.integer(1),
        name: Type.atom(
          "-test fun_info/2 local function, arity 2, multiple closure references/1-fun-0-",
        ),
        arity: Type.integer(2),
        env: Type.list([Type.integer(10), Type.integer(20)]),
        type: Type.atom("local"),
      });
    });

    it("compiled fun", () => {
      // fun(X) -> {X, A, B} end in a(A, B) of the Erlang module u
      const fun = Type.compiledFunction(
        Type.atom("u"),
        "-a/2-fun-0-",
        1,
        3,
        111932525,
        [Type.integer(1), Type.atom("b")],
        (...args) => Type.tuple(args),
      );

      assertItems(fun, {
        pid: ERTS.INIT_PID,
        module: Type.atom("u"),
        new_index: Type.integer(3),
        new_uniq: Type.bitstring([
          Type.bitstringSegment(Type.integer(3), {
            type: "integer",
            size: Type.integer(64),
          }),
          Type.bitstringSegment(Type.integer(111932525), {
            type: "integer",
            size: Type.integer(64),
          }),
        ]),
        index: Type.integer(3),
        uniq: Type.integer(111932525),
        name: Type.atom("-a/2-fun-0-"),
        arity: Type.integer(1),
        env: Type.list([Type.integer(1), Type.atom("b")]),
        type: Type.atom("local"),
      });
    });

    it("compiled fun made before its code was known, once the code is there", () => {
      const fun = Type.compiledFunction(
        Type.atom("fun_info_test_late_code"),
        null,
        1,
        0,
        123,
        [],
        Interpreter.PENDING_LAMBDA,
      );

      Interpreter.defineCompiledLambda(
        "fun_info_test_late_code",
        "-a/1-fun-0-",
        1,
        0,
        123,
        (x) => x,
      );

      const name = Type.tupleGet(fun_info(fun, Type.atom("name")), 1);

      assert.deepStrictEqual(name, Type.atom("-a/1-fun-0-"));
    });

    // Client only, the BEAM has no such funs.
    it("local function defined outside of any module", () => {
      const fun = Type.anonymousFunction(0, [], Interpreter.buildContext());
      const module = Type.tupleGet(fun_info(fun, Type.atom("module")), 1);

      assert.strictEqual(module, Type.nil());
    });

    it("local function made in the same expression as a match", () => {
      // {x = 1, fn -> 2 end}, with y = 3 bound before
      const context = contextFixture({vars: {y: integer3}});
      Interpreter.matchOperator(integer1, Type.variablePattern("x"), context);

      const fun = Type.anonymousFunction(0, [], context);
      const env = Type.tupleGet(fun_info(fun, Type.atom("env")), 1);

      assert.deepStrictEqual(env, Type.list([integer3]));
    });

    it("compiled fun with a new uniq, new_uniq item", () => {
      const newUniq = Type.bitstring("0123456789abcdef");

      const fun = Type.compiledFunction(
        Type.atom("u"),
        "-a/2-fun-0-",
        1,
        3,
        111932525,
        [Type.integer(1)],
        (...args) => Type.tuple(args),
        newUniq,
      );

      const result = fun_info(fun, Type.atom("new_uniq"));
      const expected = Type.tuple([Type.atom("new_uniq"), newUniq]);

      assertBoxedStrictEqual(result, expected);
    });

    it("compiled fun whose code the page doesn't hold, name item", () => {
      const fun = Type.compiledFunction(
        Type.atom("fun_info_test_no_code"),
        null,
        1,
        0,
        123,
        [],
        Interpreter.PENDING_LAMBDA,
      );

      const result = fun_info(fun, Type.atom("name"));
      const expected = Type.tuple([Type.atom("name"), Type.list()]);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first arg is not a fun", () => {
      assertBoxedError(
        () => fun_info(Type.atom("abc"), Type.atom("arity")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun"),
      );
    });

    it("raises ArgumentError if the second arg is not an atom", () => {
      const fun = Type.functionCapture(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        "fun_1",
        1,
        [],
        contextFixture(),
      );

      assertBoxedError(
        () => fun_info(fun, Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid item"),
      );
    });

    it("external function, invalid item raises ArgumentError", () => {
      const fun = Type.functionCapture(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
        "fun_1",
        1,
        [],
        contextFixture(),
      );

      assertBoxedError(
        () => fun_info(fun, Type.atom("invalid_item")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid item"),
      );
    });

    it("local function, invalid item raises ArgumentError", () => {
      const fun = Type.anonymousFunction(
        1,
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => Erlang["+/2"](context.vars.x, Type.integer(1)),
          },
        ],
        contextFixture({
          module: Type.alias(
            "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
          ),
        }),
      );

      assertBoxedError(
        () => fun_info(fun, Type.atom("invalid_item")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid item"),
      );
    });

    it("blames the first arg when neither arg is valid", () => {
      assertBoxedError(
        () => fun_info(Type.atom("abc"), Type.atom("invalid_item")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        fun_info(Type.atom("abc"), Type.atom("arity"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "fun_info",
          Type.list([Type.atom("abc"), Type.atom("arity")]),
        ),
      ]);
    });
  });

  describe("function_exported/3", () => {
    const function_exported = Erlang["function_exported/3"];

    beforeEach(() => {
      // Set up a mock Elixir module with exports tracking
      // Mirrors Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2

      // def public_fun_0, do: :ok
      Interpreter.defineElixirFunction(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2",
        "public_fun_0",
        0,
        "public",
        [
          {
            params: (_context) => [],
            guards: [],
            body: (_context) => Type.atom("ok"),
          },
        ],
      );

      // def public_fun(x), do: x + private_fun(x)
      Interpreter.defineElixirFunction(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2",
        "public_fun",
        1,
        "public",
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) =>
              Erlang["+/2"](
                context.vars.x,
                globalThis.Elixir_Hologram_Test_Fixtures_ExJsConsistency_Erlang_Module2[
                  "private_fun/1"
                ](context.vars.x),
              ),
          },
        ],
      );

      // defp private_fun(x), do: x * 2
      Interpreter.defineElixirFunction(
        "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2",
        "private_fun",
        1,
        "private",
        [
          {
            params: (_context) => [Type.variablePattern("x")],
            guards: [],
            body: (context) => Erlang["*/2"](context.vars.x, Type.integer(2)),
          },
        ],
      );
    });

    describe("Erlang module", () => {
      it("returns true for existing function", () => {
        const result = function_exported(
          Type.atom("erlang"),
          Type.atom("abs"),
          Type.integer(1),
        );

        assertBoxedTrue(result);
      });

      it("returns false for non-existing function", () => {
        const result = function_exported(
          Type.atom("erlang"),
          Type.atom("nonexistent_function"),
          Type.integer(1),
        );

        assertBoxedFalse(result);
      });

      it("returns false for wrong arity", () => {
        const result = function_exported(
          Type.atom("erlang"),
          Type.atom("abs"),
          Type.integer(2),
        );

        assertBoxedFalse(result);
      });

      it("returns false for non-existing module", () => {
        const result = function_exported(
          Type.atom("nonexistent_module"),
          Type.atom("foo"),
          Type.integer(1),
        );

        assertBoxedFalse(result);
      });
    });

    describe("Elixir module", () => {
      it("returns true for public function", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("public_fun"),
          Type.integer(1),
        );

        assertBoxedTrue(result);
      });

      it("returns false for private function", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("private_fun"),
          Type.integer(1),
        );

        assertBoxedFalse(result);
      });

      it("returns false for non-existing function", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("nonexistent_function"),
          Type.integer(1),
        );

        assertBoxedFalse(result);
      });

      it("returns false for wrong arity", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("public_fun"),
          Type.integer(2),
        );

        assertBoxedFalse(result);
      });

      it("returns false for non-existing module", () => {
        const result = function_exported(
          Type.alias("NonExistentModule"),
          Type.atom("foo"),
          Type.integer(1),
        );

        assertBoxedFalse(result);
      });
    });

    describe("module_info", () => {
      it("returns true for module_info/0 in Erlang module", () => {
        const result = function_exported(
          Type.atom("erlang"),
          Type.atom("module_info"),
          Type.integer(0),
        );

        assertBoxedTrue(result);
      });

      it("returns true for module_info/1 in Erlang module", () => {
        const result = function_exported(
          Type.atom("erlang"),
          Type.atom("module_info"),
          Type.integer(1),
        );

        assertBoxedTrue(result);
      });

      it("returns true for module_info/0 in Elixir module", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("module_info"),
          Type.integer(0),
        );

        assertBoxedTrue(result);
      });

      it("returns true for module_info/1 in Elixir module", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("module_info"),
          Type.integer(1),
        );

        assertBoxedTrue(result);
      });

      it("returns false for module_info with other arity", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("module_info"),
          Type.integer(2),
        );

        assertBoxedFalse(result);
      });

      it("returns false for module_info/0 in non-existing module", () => {
        const result = function_exported(
          Type.alias("NonExistentModule"),
          Type.atom("module_info"),
          Type.integer(0),
        );

        assertBoxedFalse(result);
      });
    });

    describe("arity edge cases", () => {
      it("returns true for arity 0", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("public_fun_0"),
          Type.integer(0),
        );

        assertBoxedTrue(result);
      });

      it("returns false for negative arity", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("public_fun"),
          Type.integer(-1),
        );

        assertBoxedFalse(result);
      });

      it("returns false for arity greater than 255", () => {
        const result = function_exported(
          Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module2"),
          Type.atom("public_fun"),
          Type.integer(256),
        );

        assertBoxedFalse(result);
      });
    });

    describe("errors", () => {
      it("raises ArgumentError if module is not an atom", () => {
        assertBoxedError(
          () =>
            function_exported(
              Type.bitstring("not_atom"),
              Type.atom("foo"),
              Type.integer(1),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an atom"),
        );
      });

      it("raises ArgumentError if function is not an atom", () => {
        assertBoxedError(
          () =>
            function_exported(
              Type.atom("erlang"),
              Type.bitstring("not_atom"),
              Type.integer(1),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an atom"),
        );
      });

      it("raises ArgumentError if arity is not an integer", () => {
        assertBoxedError(
          () =>
            function_exported(
              Type.atom("erlang"),
              Type.atom("abs"),
              Type.float(2.0),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(3, "not an integer"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["function_exported/3"](
          Type.integer(1),
          Type.atom("f"),
          Type.integer(1),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "function_exported",
          Type.list([Type.integer(1), Type.atom("f"), Type.integer(1)]),
        ),
      ]);
    });
  });

  describe("get/0", () => {
    const erase = Erlang["erase/1"];
    const get = Erlang["get/0"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns an empty list for an empty dictionary", () => {
      assert.deepStrictEqual(get(), Type.list());
    });

    it("returns an empty list once the last key is erased", () => {
      put(atomA, integer1);
      erase(atomA);

      assert.deepStrictEqual(get(), Type.list());
    });

    it("returns the key-value pairs", () => {
      put(atomB, integer2);
      put(atomA, integer1);

      assert.deepStrictEqual(
        Erlang_Lists["sort/1"](get()),
        Type.list([
          Type.tuple([atomA, integer1]),
          Type.tuple([atomB, integer2]),
        ]),
      );
    });

    it("keeps the dictionary as it was", () => {
      put(atomA, integer1);
      get();

      assert.deepStrictEqual(get(), Type.list([Type.tuple([atomA, integer1])]));
    });

    it("doesn't see the dictionary of another process", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = get();
          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.list());
      assert.deepStrictEqual(get(), Type.list([Type.tuple([atomA, integer1])]));
    });
  });

  describe("get/1", () => {
    const get = Erlang["get/1"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns :undefined for a missing key", () => {
      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
    });

    it("returns the stored value", () => {
      put(atomA, integer1);
      put(atomB, integer2);

      assert.deepStrictEqual(get(atomA), integer1);
      assert.deepStrictEqual(get(atomB), integer2);
    });

    it("returns a stored nil", () => {
      put(atomA, Type.nil());

      assert.deepStrictEqual(get(atomA), Type.nil());
    });

    it("returns a stored :undefined", () => {
      put(atomA, Type.atom("undefined"));

      assert.deepStrictEqual(get(atomA), Type.atom("undefined"));
    });

    it("returns the last value of an overwritten key", () => {
      put(atomA, integer1);
      put(atomA, integer2);

      assert.deepStrictEqual(get(atomA), integer2);
    });

    it("treats 1 and 1.0 as different keys", () => {
      put(integer1, atomA);

      assert.deepStrictEqual(get(integer1), atomA);
      assert.deepStrictEqual(get(float1), Type.atom("undefined"));
    });

    it("finds a compound key", () => {
      const buildKey = () => Type.tuple([atomA, Type.list([integer1, float2])]);

      put(buildKey(), integer3);

      assert.deepStrictEqual(get(buildKey()), integer3);
    });

    it("doesn't see the dictionary of another process", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = get(atomA);
          return result;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.atom("undefined"));
      assert.deepStrictEqual(get(atomA), integer1);
    });
  });

  describe("get_keys/0", () => {
    const erase = Erlang["erase/1"];
    const getKeys = Erlang["get_keys/0"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns an empty list for an empty dictionary", () => {
      assert.deepStrictEqual(getKeys(), Type.list());
    });

    it("returns an empty list once the last key is erased", () => {
      put(atomA, integer1);
      erase(atomA);

      assert.deepStrictEqual(getKeys(), Type.list());
    });

    it("returns the keys", () => {
      put(atomB, integer2);
      put(atomA, integer1);

      assert.deepStrictEqual(
        Erlang_Lists["sort/1"](getKeys()),
        Type.list([atomA, atomB]),
      );
    });

    it("doesn't see the dictionary of another process", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = getKeys();
          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.list());
      assert.deepStrictEqual(getKeys(), Type.list([atomA]));
    });
  });

  describe("get_keys/1", () => {
    const getKeys = Erlang["get_keys/1"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns an empty list for an empty dictionary", () => {
      assert.deepStrictEqual(getKeys(integer1), Type.list());
    });

    it("returns an empty list when no key has the value", () => {
      put(atomA, integer1);

      assert.deepStrictEqual(getKeys(integer2), Type.list());
    });

    it("returns the keys that have the value", () => {
      put(atomB, integer1);
      put(atomC, integer2);
      put(atomA, integer1);

      assert.deepStrictEqual(
        Erlang_Lists["sort/1"](getKeys(integer1)),
        Type.list([atomA, atomB]),
      );
    });

    it("treats 1 and 1.0 as different values", () => {
      put(atomA, integer1);
      put(atomB, float1);

      assert.deepStrictEqual(getKeys(integer1), Type.list([atomA]));
      assert.deepStrictEqual(getKeys(float1), Type.list([atomB]));
    });

    it("finds a compound value", () => {
      const buildValue = () =>
        Type.tuple([atomA, Type.list([integer1, float2])]);

      put(atomB, buildValue());

      assert.deepStrictEqual(getKeys(buildValue()), Type.list([atomB]));
    });

    it("doesn't see the dictionary of another process", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let result = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          result = getKeys(integer1);
          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(result, Type.list());
      assert.deepStrictEqual(getKeys(integer1), Type.list([atomA]));
    });
  });

  describe("hd/1", () => {
    const hd = Erlang["hd/1"];

    it("returns the first item in the list", () => {
      const list = Type.list([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      const result = hd(list);

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("raises ArgumentError if the argument is an empty list", () => {
      assertBoxedError(
        () => hd(Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a nonempty list"),
      );
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => hd(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a nonempty list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["hd/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("hd", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("hibernate/3", () => {
    const hibernate = Erlang["hibernate/3"];

    const module = Type.alias(
      "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
    );

    const fun = Type.atom("fun_0");

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => hibernate(integer123, fun, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => hibernate(module, integer123, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not a list", () => {
      assertBoxedError(
        () => hibernate(module, fun, integer123),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument is not a proper list", () => {
      assertBoxedError(
        () =>
          hibernate(
            module,
            Type.atom("fun_2"),
            Type.improperList([integer1, integer2]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertBoxedError(
        () => hibernate(integer1, integer2, integer3),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not an atom"],
          [3, "not a list"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.atom("m"), Type.atom("f"), Type.atom("bad")];
      let caught;

      try {
        hibernate(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("hibernate", Type.list(args)),
      ]);
    });

    // Client-only: on the BEAM the process sleeps, or runs the function when a message is waiting.
    it("throws for valid arguments, also when a message is waiting", () => {
      const assertThrows = () =>
        assert.throw(
          () => hibernate(module, fun, Type.list()),
          HologramInterpreterError,
          ":erlang.hibernate/3 can't make the process sleep here, because it was called from code that can't pause",
        );

      Scheduler.reset();
      ERTS.scheduler = Scheduler;

      try {
        assertThrows();

        Scheduler.send(ERTS.INIT_PID, atomA);
        assertThrows();

        assert.deepStrictEqual(Scheduler.current().mailbox, [atomA]);
      } finally {
        Scheduler.reset();
        ERTS.scheduler = null;
      }
    });
  });

  describe("insert_element/3", () => {
    const insert_element = Erlang["insert_element/3"];

    it("inserts the given value into an empty tuple", () => {
      const result = insert_element(integer1, Type.tuple(), atomA);

      assert.deepStrictEqual(result, Type.tuple([atomA]));
    });

    it("inserts the given value at the beginning of a one-element tuple", () => {
      const result = insert_element(integer1, Type.tuple([integer1]), atomA);

      assert.deepStrictEqual(result, Type.tuple([atomA, integer1]));
    });

    it("inserts the given value at the end of a one-element tuple", () => {
      const result = insert_element(integer2, Type.tuple([integer1]), atomA);

      assert.deepStrictEqual(result, Type.tuple([integer1, atomA]));
    });

    it("inserts the given value at the beginning of a multi-element tuple", () => {
      const result = insert_element(integer1, tuple2, atomA);

      assert.deepStrictEqual(result, Type.tuple([atomA, integer1, integer2]));
    });

    it("inserts the given value into the middle of a multi-element tuple", () => {
      const result = insert_element(integer2, tuple2, atomA);

      assert.deepStrictEqual(result, Type.tuple([integer1, atomA, integer2]));
    });

    it("inserts the given value at the end of a multi-element tuple", () => {
      const result = insert_element(integer3, tuple2, atomA);

      assert.deepStrictEqual(result, Type.tuple([integer1, integer2, atomA]));
    });

    it("raises ArgumentError if the first argument is not an integer", () => {
      assertBoxedError(
        () => insert_element(atomB, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is not a tuple", () => {
      assertBoxedError(
        () => insert_element(integer1, atomB, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the index is larger than the size of the tuple plus one", () => {
      assertBoxedError(
        () => insert_element(integer4, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the index is not positive", () => {
      assertBoxedError(
        () => insert_element(integer0, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["insert_element/3"](
          Type.atom("a"),
          Type.atom("b"),
          Type.atom("c"),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "insert_element",
          Type.list([Type.atom("a"), Type.atom("b"), Type.atom("c")]),
        ),
      ]);
    });
  });

  describe("integer_to_binary/1", () => {
    it("delegates to integer_to_binary/2", () => {
      const integer = Type.integer(123123);
      const result = Erlang["integer_to_binary/1"](integer);
      const expected = Erlang["integer_to_binary/2"](integer, Type.integer(10));

      assert.deepStrictEqual(result, expected);
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["integer_to_binary/1"](Type.atom("a"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("integer_to_binary", Type.list([Type.atom("a")])),
      ]);
    });
  });

  describe("integer_to_binary/2", () => {
    const integer_to_binary = Erlang["integer_to_binary/2"];

    describe("positive integer", () => {
      it("base = 1", () => {
        assertBoxedError(
          () => integer_to_binary(Type.integer(123123), Type.integer(1)),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
        );
      });

      it("base = 2", () => {
        const result = integer_to_binary(Type.integer(123123), Type.integer(2));

        const expected = Type.bitstring("11110000011110011");

        assert.deepStrictEqual(result, expected);
      });

      it("base = 16", () => {
        const result = integer_to_binary(
          Type.integer(123123),
          Type.integer(16),
        );

        const expected = Type.bitstring("1E0F3");

        assert.deepStrictEqual(result, expected);
      });

      it("base = 36", () => {
        const result = integer_to_binary(Type.integer(123123), integer36);
        const expected = Type.bitstring("2N03");

        assert.deepStrictEqual(result, expected);
      });

      it("base = 37", () => {
        assertBoxedError(
          () => integer_to_binary(Type.integer(123123), Type.integer(37)),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
        );
      });
    });

    it("negative integer", () => {
      const result = integer_to_binary(Type.integer(-123123), Type.integer(16));

      const expected = Type.bitstring("-1E0F3");

      assert.deepStrictEqual(result, expected);
    });

    it("1st argument (integer) is not an integer", () => {
      assertBoxedError(
        () => integer_to_binary(Type.atom("abc"), Type.integer(16)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("2nd argument (base) is not an integer", () => {
      assertBoxedError(
        () => integer_to_binary(Type.integer(123123), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["integer_to_binary/2"](Type.atom("a"), Type.integer(10));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "integer_to_binary",
          Type.list([Type.atom("a"), Type.integer(10)]),
        ),
      ]);
    });
  });

  describe("integer_to_list/1", () => {
    const integer_to_list_1 = Erlang["integer_to_list/1"];
    const integer_to_list_2 = Erlang["integer_to_list/2"];

    it("delegates to integer_to_list/2 with base 10", () => {
      const result = integer_to_list_1(integer123);
      const expected = integer_to_list_2(integer123, integer10);

      assert.deepStrictEqual(result, expected);
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["integer_to_list/1"](Type.atom("a"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("integer_to_list", Type.list([Type.atom("a")])),
      ]);
    });
  });

  describe("integer_to_list/2", () => {
    const integer_to_list_2 = Erlang["integer_to_list/2"];

    const toCharlist = (str) =>
      Type.list([...str].map((char) => Type.integer(char.charCodeAt(0))));

    it("base 2 (min allowed value for base param)", () => {
      const result = integer_to_list_2(integer123, integer2);

      assert.deepStrictEqual(result, toCharlist("1111011"));
    });

    it("base 10", () => {
      const result = integer_to_list_2(integer123, integer10);

      assert.deepStrictEqual(result, toCharlist("123"));
    });

    it("base 36 (max allowed value for base param)", () => {
      const result = integer_to_list_2(integer123, integer36);

      assert.deepStrictEqual(result, toCharlist("3F"));
    });

    it("negative integer, base 10", () => {
      const result = integer_to_list_2(Type.integer(-123), integer10);

      assert.deepStrictEqual(result, toCharlist("-123"));
    });

    it("negative integer, base other than 10", () => {
      const result = integer_to_list_2(Type.integer(-123), integer16);

      assert.deepStrictEqual(result, toCharlist("-7B"));
    });

    it("zero, base 10", () => {
      const result = integer_to_list_2(integer0, integer10);

      assert.deepStrictEqual(result, toCharlist("0"));
    });

    it("zero, base other than 10", () => {
      const result = integer_to_list_2(integer0, integer16);

      assert.deepStrictEqual(result, toCharlist("0"));
    });

    describe("error cases", () => {
      it("raises ArgumentError when the first argument is not an integer", () => {
        assertBoxedError(
          () => integer_to_list_2(Type.float(3.14), integer10),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not an integer"),
        );
      });

      it("raises ArgumentError when base is not an integer", () => {
        assertBoxedError(
          () => integer_to_list_2(integer123, Type.float(3.14)),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
        );
      });

      it("raises ArgumentError for base < 2", () => {
        assertBoxedError(
          () => integer_to_list_2(integer123, integer1),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
        );
      });

      it("raises ArgumentError for base > 36", () => {
        assertBoxedError(
          () => integer_to_list_2(integer123, Type.integer(37)),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not an integer in the range 2 through 36"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["integer_to_list/2"](Type.atom("a"), Type.integer(50));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "integer_to_list",
          Type.list([Type.atom("a"), Type.integer(50)]),
        ),
      ]);
    });
  });

  describe("iolist_size/1", () => {
    const iolist_size = Erlang["iolist_size/1"];

    const nonBinary = Type.bitstring([
      Type.bitstringSegment(Type.integer(1), {
        type: "integer",
        size: Type.integer(3),
      }),
    ]);

    const assertNotIodata = (term) => {
      assertBoxedError(
        () => iolist_size(term),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    };

    it("binary", () => {
      assert.deepStrictEqual(
        iolist_size(Type.bitstring("abc")),
        Type.integer(3),
      );
    });

    it("binary with multi-byte characters counts bytes", () => {
      assert.deepStrictEqual(
        iolist_size(Type.bitstring("aé")),
        Type.integer(3),
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(iolist_size(Type.list()), Type.integer(0));
    });

    it("list of empty lists", () => {
      const iolist = Type.improperList([Type.list(), Type.list()]);

      assert.deepStrictEqual(iolist_size(iolist), Type.integer(0));
    });

    it("nested list with integers, binaries and a binary tail", () => {
      const iolist = Type.list([
        Type.integer(1),
        Type.improperList([
          Type.integer(2),
          Type.bitstring("ab"),
          Type.bitstring("cd"),
        ]),
      ]);

      assert.deepStrictEqual(iolist_size(iolist), Type.integer(6));
    });

    it("binary improper tail", () => {
      const iolist = Type.improperList([Type.integer(1), Type.bitstring("ab")]);

      assert.deepStrictEqual(iolist_size(iolist), Type.integer(3));
    });

    it("integers at the byte range bounds", () => {
      const iolist = Type.list([Type.integer(0), Type.integer(255)]);

      assert.deepStrictEqual(iolist_size(iolist), Type.integer(2));
    });

    it("deeply nested list", () => {
      let iolist = Type.list([Type.integer(1)]);

      for (let i = 0; i < 100_000; ++i) {
        iolist = Type.list([iolist]);
      }

      assert.deepStrictEqual(iolist_size(iolist), Type.integer(1));
    });

    it("raises ArgumentError for an integer improper tail", () => {
      assertNotIodata(Type.improperList([Type.integer(1), Type.integer(2)]));
    });

    it("raises ArgumentError for a non-binary bitstring", () => {
      assertNotIodata(nonBinary);
    });

    it("raises ArgumentError for a nested non-binary bitstring", () => {
      assertNotIodata(Type.list([Type.bitstring("a"), nonBinary]));
    });

    it("raises ArgumentError for an integer above 255", () => {
      assertNotIodata(Type.list([Type.integer(256)]));
    });

    it("raises ArgumentError for a negative integer", () => {
      assertNotIodata(Type.list([Type.integer(-1)]));
    });

    it("raises ArgumentError for a float item", () => {
      assertNotIodata(Type.list([Type.float(1.0)]));
    });

    it("raises ArgumentError for an atom", () => {
      assertNotIodata(Type.atom("a"));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        iolist_size(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("iolist_size", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("iolist_to_binary/1", () => {
    const iolist_to_binary = Erlang["iolist_to_binary/1"];

    it("returns a binary unchanged", () => {
      const binary = Bitstring.fromBytes([1, 2, 3]);

      assert.deepStrictEqual(iolist_to_binary(binary), binary);
    });

    it("delegates valid list input to :erlang.list_to_binary/1", () => {
      const fragment = Type.improperList([
        Type.bitstring("0"),
        Type.bitstring("1"),
      ]);

      const iodata = Type.improperList([
        Type.bitstring("2022"),
        Type.improperList([
          Type.integer(45),
          Type.improperList([
            fragment,
            Type.improperList([Type.integer(45), fragment]),
          ]),
        ]),
      ]);

      const result = iolist_to_binary(iodata);

      assertBoxedStrictEqual(result, Type.bitstring("2022-01-01"));
    });

    it("raises ArgumentError for non-list input", () => {
      assertBoxedError(
        () => iolist_to_binary(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("remaps invalid iolist errors from :erlang.list_to_binary/1", () => {
      const nonBinary = Type.bitstring([
        Type.bitstringSegment(Type.integer(1), {
          type: "integer",
          size: Type.integer(3),
        }),
      ]);

      assertBoxedError(
        () => iolist_to_binary(Type.list([nonBinary])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("deeply nested iolist", () => {
      const result = iolist_to_binary(
        deepIolistFixture({leaf: Type.list([Type.integer(3)])}),
      );

      const expected = Bitstring.fromBytes([
        ...Array(DEEP_NESTING).fill(1),
        3,
        ...Array(DEEP_NESTING).fill(2),
      ]);

      assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["iolist_to_binary/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("iolist_to_binary", Type.list([Type.atom("abc")])),
      ]);
    });

    describe("client-only behaviour", () => {
      it("passes on a JavaScript failure", () => {
        const failure = new RangeError("Array buffer allocation failed");
        const stub = sinon.stub(Bitstring, "concat").throws(failure);
        let caught;

        try {
          iolist_to_binary(Type.list([Type.integer(1)]));
        } catch (e) {
          caught = e;
        } finally {
          stub.restore();
        }

        assert.strictEqual(caught, failure);
      });

      it("replaces a lone surrogate with U+FFFD in the text of a list's only binary", () => {
        const result = iolist_to_binary(
          Type.list([Bitstring.fromText("a\ud800")]),
        );

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  describe("is_alive/0", () => {
    it("returns false", () => {
      assertBoxedFalse(Erlang["is_alive/0"]());
    });
  });

  describe("is_atom/1", () => {
    const is_atom = Erlang["is_atom/1"];

    it("atom", () => {
      assertBoxedTrue(is_atom(Type.atom("abc")));
    });

    it("non-atom", () => {
      assertBoxedFalse(is_atom(Type.integer(123)));
    });
  });

  describe("is_binary/1", () => {
    const is_binary = Erlang["is_binary/1"];

    it("binary bitsting", () => {
      assertBoxedTrue(is_binary(Type.bitstring("abc")));
    });

    it("non-binary bitstring", () => {
      assertBoxedFalse(is_binary(Type.bitstring([0, 1, 0])));
    });

    it("non-bitstring", () => {
      assertBoxedFalse(is_binary(Type.atom("abc")));
    });
  });

  describe("is_bitstring/1", () => {
    const is_bitstring = Erlang["is_bitstring/1"];

    it("bitstring", () => {
      assertBoxedTrue(is_bitstring(Type.bitstring([0, 1, 0])));
    });

    it("non-bitstring", () => {
      assertBoxedFalse(is_bitstring(Type.atom("abc")));
    });
  });

  describe("is_boolean/1", () => {
    const testedFun = Erlang["is_boolean/1"];

    it("boolean", () => {
      assertBoxedTrue(testedFun(Type.boolean(true)));
    });

    it("non-boolean", () => {
      assertBoxedFalse(testedFun(Type.nil()));
    });
  });

  describe("is_float/1", () => {
    const is_float = Erlang["is_float/1"];

    it("float", () => {
      assertBoxedTrue(is_float(Type.float(1.0)));
    });

    it("non-float", () => {
      assertBoxedFalse(is_float(Type.atom("abc")));
    });
  });

  describe("is_function/1", () => {
    const is_function = Erlang["is_function/1"];

    it("function", () => {
      const term = Type.anonymousFunction(
        "dummyArity",
        "dummyClauses",
        "dummyContext",
      );

      assertBoxedTrue(is_function(term));
    });

    it("non-function", () => {
      assertBoxedFalse(is_function(Type.atom("abc")));
    });
  });

  describe("is_function/2", () => {
    const is_function = Erlang["is_function/2"];

    it("function with the given arity", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedTrue(is_function(term, Type.integer(3)));
    });

    it("function with a different arity", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedFalse(is_function(term, Type.integer(4)));
    });

    it("returns false for an integer arity above 255", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedFalse(is_function(term, Type.integer(300)));
    });

    it("non-function", () => {
      assertBoxedFalse(is_function(Type.atom("abc"), Type.integer(3)));
    });

    it("raises ArgumentError when the arity is an atom", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedError(
        () => is_function(term, Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError when the arity is a float equal to the function's arity", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedError(
        () => is_function(term, Type.float(3.0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError when the arity is negative", () => {
      const term = Type.anonymousFunction(3, "dummyClauses", "dummyContext");

      assertBoxedError(
        () => is_function(term, Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError for a bad arity when the first argument is not a function", () => {
      assertBoxedError(
        () => is_function(Type.atom("abc"), Type.atom("a")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        is_function(Type.atom("abc"), Type.atom("a"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "is_function",
          Type.list([Type.atom("abc"), Type.atom("a")]),
        ),
      ]);
    });
  });

  describe("is_integer/1", () => {
    const is_integer = Erlang["is_integer/1"];

    it("integer", () => {
      assertBoxedTrue(is_integer(Type.integer(1)));
    });

    it("non-integer", () => {
      assertBoxedFalse(is_integer(Type.atom("abc")));
    });
  });

  describe("is_integer/3", () => {
    const is_integer = Erlang["is_integer/3"];

    it("integer in range", () => {
      assertBoxedTrue(is_integer(integer5, integer1, integer10));
    });

    it("integer equal to the lower bound", () => {
      assertBoxedTrue(is_integer(integer1, integer1, integer10));
    });

    it("integer equal to the upper bound", () => {
      assertBoxedTrue(is_integer(integer10, integer1, integer10));
    });

    it("integer below the lower bound", () => {
      assertBoxedFalse(is_integer(integer0, integer1, integer10));
    });

    it("integer above the upper bound", () => {
      assertBoxedFalse(is_integer(integer11, integer1, integer10));
    });

    it("float in range", () => {
      assertBoxedFalse(is_integer(float5, integer1, integer10));
    });

    it("non-number", () => {
      assertBoxedFalse(is_integer(atomAbc, integer1, integer10));
    });

    it("lower bound above the upper bound", () => {
      assertBoxedFalse(is_integer(integer5, integer10, integer1));
    });

    it("big integers in range", () => {
      const term = Type.integer(2n ** 70n);
      const upper = Type.integer(2n ** 71n);

      assertBoxedTrue(is_integer(term, integer1, upper));
    });

    it("big integer above a big upper bound", () => {
      const term = Type.integer(2n ** 71n + 1n);
      const upper = Type.integer(2n ** 71n);

      assertBoxedFalse(is_integer(term, integer1, upper));
    });

    it("small integer between big bounds", () => {
      const lower = Type.integer(-(2n ** 70n));
      const upper = Type.integer(2n ** 70n);

      assertBoxedTrue(is_integer(integer0, lower, upper));
    });

    it("integers next to each other beyond 2^53", () => {
      const bound = Type.integer(2n ** 60n);
      const term = Type.integer(2n ** 60n + 1n);

      assertBoxedFalse(is_integer(term, bound, bound));
    });

    it("raises ArgumentError when the lower bound is not an integer", () => {
      assertBoxedError(
        () => is_integer(integer5, atomA, integer10),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError when the lower bound is a float", () => {
      assertBoxedError(
        () => is_integer(integer5, float1, integer10),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError when the upper bound is not an integer", () => {
      assertBoxedError(
        () => is_integer(integer5, integer1, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError for a bad bound when the term is not an integer", () => {
      assertBoxedError(
        () => is_integer(atomA, atomA, integer10),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError for a bad upper bound when the lower bound is above it", () => {
      assertBoxedError(
        () => is_integer(integer5, integer10, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });
  });

  describe("is_list/1", () => {
    const is_list = Erlang["is_list/1"];

    it("list", () => {
      const term = Type.list([Type.integer(1), Type.integer(2)]);
      assertBoxedTrue(is_list(term));
    });

    it("non-list", () => {
      assertBoxedFalse(is_list(Type.atom("abc")));
    });
  });

  describe("is_map/1", () => {
    const is_map = Erlang["is_map/1"];

    it("map", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assertBoxedTrue(is_map(term));
    });

    it("non-map", () => {
      assertBoxedFalse(is_map(Type.atom("abc")));
    });
  });

  describe("is_map_key/2", () => {
    const is_map_key = Erlang["is_map_key/2"];

    it("returns true if the given map has the given key", () => {
      assertBoxedTrue(is_map_key(atomB, mapA1B2));
    });

    it("returns false if the given map doesn't have the given key", () => {
      assertBoxedFalse(is_map_key(atomC, mapA1B2));
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => is_map_key(atomA, atomAbc),
        "BadMapError",
        buildBadMapErrorMsg(atomAbc),
      );
    });
  });

  describe("is_number/1", () => {
    const is_number = Erlang["is_number/1"];

    it("float", () => {
      assertBoxedTrue(is_number(Type.float(1.0)));
    });

    it("integer", () => {
      assertBoxedTrue(is_number(Type.integer(1)));
    });

    it("non-number", () => {
      assertBoxedFalse(is_number(Type.atom("abc")));
    });
  });

  describe("is_pid/1", () => {
    const is_pid = Erlang["is_pid/1"];

    it("pid", () => {
      const term = Type.pid("my_node@my_host", [11, 222, 0]);
      assertBoxedTrue(is_pid(term));
    });

    it("non-pid", () => {
      assertBoxedFalse(is_pid(Type.atom("abc")));
    });
  });

  describe("is_port/1", () => {
    const is_port = Erlang["is_port/1"];

    it("port", () => {
      const term = Type.port("nonode@nohost", [11, 0]);
      assertBoxedTrue(is_port(term));
    });

    it("non-port", () => {
      assertBoxedFalse(is_port(Type.atom("abc")));
    });
  });

  describe("is_process_alive/1", () => {
    const is_process_alive = Erlang["is_process_alive/1"];

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("the process itself", () => {
      assertBoxedTrue(is_process_alive(Scheduler.current().pid));
    });

    it("process that waits", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      assertBoxedTrue(is_process_alive(process.pid));
    });

    it("process that hasn't run yet", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);

      assertBoxedTrue(is_process_alive(process.pid));
    });

    it("process that has ended", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      assertBoxedFalse(is_process_alive(process.pid));
    });

    it("process of another creation of the local node", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        0,
        0,
        ERTS.nodeTable.clientCreation + 1,
      ]);

      assertBoxedFalse(is_process_alive(pid));
    });

    it("raises ArgumentError if the process is of another node", () => {
      assertBoxedError(
        () => is_process_alive(Type.pid("a@host", [5, 0, 7])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local pid"),
      );
    });

    it("raises ArgumentError if the argument is not a PID", () => {
      assertBoxedError(
        () => is_process_alive(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        is_process_alive(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("is_process_alive", Type.list([Type.atom("abc")])),
      ]);
    });

    // Client-only, with no Elixir consistency twin - the server always has a scheduler.
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      const pid = Scheduler.current().pid;
      ERTS.scheduler = null;

      for (const arg of [pid, Type.atom("abc")]) {
        assert.throw(
          () => is_process_alive(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("is_record/1", () => {
    const is_record = Erlang["is_record/1"];

    it("exported native record", () => {
      assertBoxedTrue(is_record(nativeRecordFixture()));
    });

    it("non-exported native record", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assertBoxedTrue(is_record(record));
    });

    it("tuple", () => {
      const term = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assertBoxedFalse(is_record(term));
    });

    it("atom", () => {
      assertBoxedFalse(is_record(Type.atom("point")));
    });
  });

  describe("is_record/2", () => {
    const is_record = Erlang["is_record/2"];

    it("tuple with the given tag", () => {
      const term = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assertBoxedTrue(is_record(term, Type.atom("point")));
    });

    it("tuple with another tag", () => {
      const term = Type.tuple([Type.atom("point"), Type.integer(1)]);
      assertBoxedFalse(is_record(term, Type.atom("line")));
    });

    it("empty tuple", () => {
      assertBoxedFalse(is_record(Type.tuple([]), Type.atom("point")));
    });

    it("non-tuple", () => {
      assertBoxedFalse(is_record(Type.atom("point"), Type.atom("point")));
    });

    it("own module's native record with the given name", () => {
      const record = nativeRecordFixture(undefined, {module: "my_mod"});
      assertBoxedTrue(is_record(record, Type.atom("point")));
    });

    it("another module's non-exported native record with the given name", () => {
      const record = nativeRecordFixture(undefined, {
        module: "other_mod",
        isExported: false,
      });

      assertBoxedTrue(is_record(record, Type.atom("point")));
    });

    it("native record with another name", () => {
      assertBoxedFalse(is_record(nativeRecordFixture(), Type.atom("line")));
    });

    // OTP's error formatter blames the 1st argument, though the tag is the 2nd.
    it("raises ArgumentError if the tag is not an atom", () => {
      assertBoxedError(
        () => is_record(Type.tuple([Type.integer(1)]), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("error frame carries args and error_info", () => {
      const term = Type.tuple([Type.integer(1)]);
      let caught;

      try {
        Erlang["is_record/2"](term, Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("is_record", Type.list([term, Type.integer(1)])),
      ]);
    });
  });

  describe("is_record/3", () => {
    const is_record = Erlang["is_record/3"];
    const point = Type.tuple([Type.atom("point"), Type.integer(1)]);

    it("tuple of the given size with the given tag", () => {
      assertBoxedTrue(is_record(point, Type.atom("point"), Type.integer(2)));
    });

    it("tuple of another size", () => {
      assertBoxedFalse(is_record(point, Type.atom("point"), Type.integer(3)));
    });

    it("tuple with another tag", () => {
      assertBoxedFalse(is_record(point, Type.atom("line"), Type.integer(2)));
    });

    it("negative size", () => {
      assertBoxedFalse(is_record(point, Type.atom("point"), Type.integer(-2)));
    });

    it("empty tuple with size 0", () => {
      assertBoxedFalse(
        is_record(Type.tuple([]), Type.atom("point"), Type.integer(0)),
      );
    });

    it("largest small integer size", () => {
      const size = Type.integer(2n ** 59n - 1n);
      assertBoxedFalse(is_record(point, Type.atom("point"), size));
    });

    it("smallest small integer size", () => {
      const size = Type.integer(-(2n ** 59n));
      assertBoxedFalse(is_record(point, Type.atom("point"), size));
    });

    it("atom name with a tuple", () => {
      assertBoxedFalse(is_record(point, Type.atom("nr"), Type.atom("point")));
    });

    it("exported native record with the given module and name", () => {
      assertBoxedTrue(
        is_record(nativeRecordFixture(), Type.atom("nr"), Type.atom("point")),
      );
    });

    it("non-exported native record with the given module and name", () => {
      const record = nativeRecordFixture(undefined, {isExported: false});
      assertBoxedTrue(is_record(record, Type.atom("nr"), Type.atom("point")));
    });

    it("native record from another module", () => {
      assertBoxedFalse(
        is_record(
          nativeRecordFixture(),
          Type.atom("other"),
          Type.atom("point"),
        ),
      );
    });

    it("native record with another name", () => {
      assertBoxedFalse(
        is_record(nativeRecordFixture(), Type.atom("nr"), Type.atom("line")),
      );
    });

    it("native record with an integer size", () => {
      assertBoxedFalse(
        is_record(nativeRecordFixture(), Type.atom("nr"), Type.integer(3)),
      );
    });

    it("raises ArgumentError if the size is above the small integer range", () => {
      assertBoxedError(
        () => is_record(point, Type.atom("point"), Type.integer(2n ** 59n)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the size is below the small integer range", () => {
      assertBoxedError(
        () =>
          is_record(point, Type.atom("point"), Type.integer(-(2n ** 59n) - 1n)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => is_record(point, Type.integer(1), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not an atom or an integer", () => {
      assertBoxedError(
        () => is_record(point, Type.atom("point"), Type.float(2.0)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError if both the second and third arguments are invalid", () => {
      assertBoxedError(
        () => is_record(point, Type.integer(1), Type.float(2.0)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "not an atom"],
          [3, "not an integer"],
        ]),
      );
    });

    // OTP's error formatter blames an atom third argument too.
    it("raises ArgumentError if the second argument is not an atom and the third is an atom", () => {
      assertBoxedError(
        () => is_record(point, Type.integer(1), Type.atom("point")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [2, "not an atom"],
          [3, "not an integer"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["is_record/3"](point, Type.integer(1), Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "is_record",
          Type.list([point, Type.integer(1), Type.integer(2)]),
        ),
      ]);
    });
  });

  describe("is_reference/1", () => {
    const is_reference = Erlang["is_reference/1"];

    it("reference", () => {
      const term = Type.reference("nonode@nohost", [0, 1, 2, 3]);
      assertBoxedTrue(is_reference(term));
    });

    it("non-reference", () => {
      assertBoxedFalse(is_reference(Type.atom("abc")));
    });
  });

  describe("is_tuple/1", () => {
    const is_tuple = Erlang["is_tuple/1"];

    it("tuple", () => {
      const term = Type.tuple([Type.integer(1), Type.integer(2)]);
      assertBoxedTrue(is_tuple(term));
    });

    it("non-tuple", () => {
      assertBoxedFalse(is_tuple(Type.atom("abc")));
    });
  });

  describe("length/1", () => {
    const length = Erlang["length/1"];

    it("returns the number of items in the list", () => {
      const term = Type.list([Type.integer(1), Type.integer(2)]);
      assert.deepStrictEqual(length(term), Type.integer(2));
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => length(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    // A list has no length until it is walked to the end, and an improper one
    // has no end to reach.
    it("raises ArgumentError if the argument is an improper list", () => {
      assertBoxedError(
        () => length(Type.improperList([Type.integer(1), Type.integer(2)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["length/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("length", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("link/1", () => {
    const link = Erlang["link/1"];
    const remotePid = Type.pid("a@host", [5, 0, 7]);

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    function spawnWaiting() {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      return process;
    }

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    function linkedPids(process) {
      return [...(process.links?.values() ?? [])];
    }

    it("links the caller and the process with the PID", () => {
      const process = spawnWaiting();
      const caller = Scheduler.current();

      assertBoxedTrue(link(process.pid));
      assert.deepStrictEqual(linkedPids(caller), [process.pid]);
      assert.deepStrictEqual(linkedPids(process), [caller.pid]);
    });

    it("makes one link when called twice", () => {
      const process = spawnWaiting();
      const caller = Scheduler.current();

      assertBoxedTrue(link(process.pid));
      assertBoxedTrue(link(process.pid));
      assert.deepStrictEqual(linkedPids(caller), [process.pid]);
      assert.deepStrictEqual(linkedPids(process), [caller.pid]);
    });

    it("does nothing for the caller itself", () => {
      const caller = Scheduler.current();

      assertBoxedTrue(link(caller.pid));
      assert.deepStrictEqual(linkedPids(caller), []);
    });

    it("raises ErlangError for a process that has ended", () => {
      assertBoxedError(
        () => link(deadPid()),
        "ErlangError",
        buildErlangErrorMsg(":noproc"),
      );
    });

    it("raises ErlangError for a PID of the client's node from another creation", () => {
      assertBoxedError(
        () => link(Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7])),
        "ErlangError",
        buildErlangErrorMsg(":noproc"),
      );
    });

    it("raises ErlangError for a port, also of the client's node from another creation, since the client has none open", () => {
      for (const port of [closedPort, otherCreationPort]) {
        assertBoxedError(
          () => link(port),
          "ErlangError",
          buildErlangErrorMsg(":noproc"),
        );
      }
    });

    it("gives a caller that traps exits an EXIT message for a process that has ended", () => {
      const pid = deadPid();
      const caller = Scheduler.current();
      caller.trapExit = true;

      assertBoxedTrue(link(pid));

      assert.deepStrictEqual(caller.mailbox, [
        Type.tuple([Type.atom("EXIT"), pid, Type.atom("noproc")]),
      ]);

      assert.deepStrictEqual(linkedPids(caller), []);
    });

    it("gives a caller that traps exits an EXIT message for a PID of the client's node from another creation", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]);
      const caller = Scheduler.current();
      caller.trapExit = true;

      assertBoxedTrue(link(pid));

      assert.deepStrictEqual(caller.mailbox, [
        Type.tuple([Type.atom("EXIT"), pid, Type.atom("noproc")]),
      ]);
    });

    it("gives a caller that traps exits an EXIT message for a port, also of the client's node from another creation", () => {
      const caller = Scheduler.current();
      caller.trapExit = true;

      assertBoxedTrue(link(closedPort));
      assertBoxedTrue(link(otherCreationPort));

      assert.deepStrictEqual(caller.mailbox, [
        Type.tuple([Type.atom("EXIT"), closedPort, Type.atom("noproc")]),
        Type.tuple([Type.atom("EXIT"), otherCreationPort, Type.atom("noproc")]),
      ]);
    });

    it("gives a caller that traps exits an EXIT message for a process of another node", () => {
      const caller = Scheduler.current();
      caller.trapExit = true;

      assertBoxedTrue(link(remotePid));

      assert.deepStrictEqual(caller.mailbox, [
        Type.tuple([Type.atom("EXIT"), remotePid, Type.atom("noconnection")]),
      ]);

      assert.deepStrictEqual(linkedPids(caller), []);
    });

    it("ends the caller for a process of another node when it doesn't trap exits", () => {
      let reason = null;

      const process = Scheduler.spawn(() => {
        link(remotePid);
        reason = "not ended";

        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.isNull(reason);
      assert.strictEqual(process.status, "exited");
      assert.deepStrictEqual(process.exitReason, Type.atom("noconnection"));
    });

    // Client-only: the root process can't end, so the call stops with the exit.
    it("throws a ProcessExit outside the loop for a process of another node when the caller doesn't trap exits", () => {
      const error = catchError(() => link(remotePid));

      assert.instanceOf(error, ProcessExit);
      assert.deepStrictEqual(error.reason, Type.atom("noconnection"));
    });

    it("raises ArgumentError if the argument is not a pid or a port", () => {
      assertBoxedError(
        () => link(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid or a port"),
      );
    });

    it("raises ArgumentError if the argument is a port of another node", () => {
      assertBoxedError(
        () => link(remotePort),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the port identifier does not refer to an existing port",
        ),
      );
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => link(atomA)).stacktrace, [
        ertsErrorFrame("link", Type.list([atomA])),
      ]);

      assert.deepStrictEqual(catchError(() => link(closedPort)).stacktrace, [
        ertsErrorFrame("link", Type.list([closedPort])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [ERTS.INIT_PID, atomA]) {
        assert.throw(
          () => link(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("list_to_atom/1", () => {
    const list_to_atom = Erlang["list_to_atom/1"];

    it("empty list", () => {
      const result = list_to_atom(Type.list());

      assert.deepStrictEqual(result, Type.atom(""));
    });

    it("ASCII characters", () => {
      // ~c"abc" = [97, 98, 99]
      const result = list_to_atom(
        Type.list([Type.integer(97), Type.integer(98), Type.integer(99)]),
      );

      assert.deepStrictEqual(result, Type.atom("abc"));
    });

    it("Unicode characters", () => {
      // ~c"全息图" = [20840, 24687, 22270]
      const result = list_to_atom(
        Type.list([
          Type.integer(20_840),
          Type.integer(24_687),
          Type.integer(22_270),
        ]),
      );

      assert.deepStrictEqual(result, Type.atom("全息图"));
    });

    it("mixed ASCII and Unicode characters", () => {
      // ~c"aπb" = [97, 960, 98]
      const result = list_to_atom(
        Type.list([Type.integer(97), Type.integer(960), Type.integer(98)]),
      );

      assert.deepStrictEqual(result, Type.atom("aπb"));
    });

    it("single character", () => {
      // ~c"a" = [97]
      const result = list_to_atom(Type.list([Type.integer(97)]));

      assert.deepStrictEqual(result, Type.atom("a"));
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => list_to_atom(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is an improper list", () => {
      assertBoxedError(
        () =>
          list_to_atom(Type.improperList([Type.integer(97), Type.integer(98)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("raises ArgumentError if list contains non-integer element", () => {
      assertBoxedError(
        () =>
          list_to_atom(
            Type.list([Type.integer(97), Type.atom("x"), Type.integer(99)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });

    it("raises ArgumentError if list contains invalid codepoint", () => {
      assertBoxedError(
        () => list_to_atom(Type.list([Type.integer(-1)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });

    it("raises ArgumentError if list contains a surrogate code point", () => {
      assertBoxedError(
        () => list_to_atom(Type.list([Type.integer(0xd800)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });

    it("raises ArgumentError if given a binary instead of a charlist", () => {
      assertBoxedError(
        () => list_to_atom(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if given chardata with nested list", () => {
      assertBoxedError(
        () =>
          list_to_atom(
            Type.list([
              Type.list([Type.integer(97), Type.integer(98)]),
              Type.integer(99),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });

    it("raises ArgumentError if given iolist containing binary", () => {
      assertBoxedError(
        () => list_to_atom(Type.list([Type.integer(97), Type.bitstring("bc")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["list_to_atom/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_atom", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("list_to_binary/1", () => {
    const list_to_binary = Erlang["list_to_binary/1"];

    it("empty list", () => {
      const result = list_to_binary(Type.list());

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("list of integers", () => {
      const result = list_to_binary(
        Type.list([Type.integer(1), Type.integer(2), Type.integer(3)]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3]));
    });

    it("list of binaries", () => {
      const result = list_to_binary(
        Type.list([Bitstring.fromBytes([1, 2]), Bitstring.fromBytes([3, 4])]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3, 4]));
    });

    it("binary that isn't valid UTF-8, text already read, and text binary", () => {
      const bin = Bitstring.fromBytes([255, 254]);
      Bitstring.maybeSetTextFromBytes(bin);
      assert.isFalse(Bitstring.toText(bin));

      const result = list_to_binary(Type.list([bin, Type.bitstring("a")]));

      assert.deepStrictEqual(result, Bitstring.fromBytes([255, 254, 97]));
    });

    it("nested list", () => {
      const result = list_to_binary(
        Type.list([
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list([Type.integer(3), Type.integer(4)]),
        ]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3, 4]));
    });

    it("deeply nested list", () => {
      const result = list_to_binary(
        Type.list([
          Type.list([
            Type.integer(1),
            Type.list([
              Type.integer(2),
              Type.list([Type.integer(3), Type.list([Type.integer(4)])]),
            ]),
          ]),
        ]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3, 4]));
    });

    it("improper list with binary tail", () => {
      const result = list_to_binary(
        Type.improperList([Type.integer(1), Bitstring.fromBytes([2, 3])]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3]));
    });

    it("nested improper list with binary tail inside a proper list", () => {
      const result = list_to_binary(
        Type.list([
          Type.integer(1),
          Type.improperList([Type.integer(2), Bitstring.fromBytes([3])]),
          Type.integer(4),
        ]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([1, 2, 3, 4]));
    });

    it("nested improper list with list tail", () => {
      const fragment = Type.improperList([
        Type.bitstring("0"),
        Type.bitstring("1"),
      ]);

      const iodata = Type.improperList([
        Type.bitstring("2022"),
        Type.improperList([
          Type.integer(45),
          Type.improperList([
            fragment,
            Type.improperList([Type.integer(45), fragment]),
          ]),
        ]),
      ]);

      const result = list_to_binary(iodata);

      assertBoxedStrictEqual(result, Type.bitstring("2022-01-01"));
    });

    it("mixed integers and binaries (iolist from doc example)", () => {
      const bin1 = Bitstring.fromBytes([1, 2, 3]);
      const bin2 = Bitstring.fromBytes([4, 5]);
      const bin3 = Bitstring.fromBytes([6]);

      const result = list_to_binary(
        Type.improperList([
          bin1,
          Type.integer(1),
          Type.list([Type.integer(2), Type.integer(3), bin2]),
          Type.integer(4),
          bin3,
        ]),
      );

      assert.deepStrictEqual(
        result,
        Bitstring.fromBytes([1, 2, 3, 1, 2, 3, 4, 5, 4, 6]),
      );
    });

    it("list with empty sublists", () => {
      const result = list_to_binary(
        Type.list([Type.list(), Type.list(), Type.list()]),
      );

      assert.deepStrictEqual(result, Type.bitstring(""));
    });

    it("boundary values 0 and 255", () => {
      const result = list_to_binary(
        Type.list([Type.integer(0), Type.integer(255)]),
      );

      assert.deepStrictEqual(result, Bitstring.fromBytes([0, 255]));
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => list_to_binary(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if the argument is a binary", () => {
      assertBoxedError(
        () => list_to_binary(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if list contains an atom", () => {
      assertBoxedError(
        () => list_to_binary(Type.list([Type.atom("abc")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if list contains a float", () => {
      assertBoxedError(
        () => list_to_binary(Type.list([Type.float(1.0)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if list contains an integer greater than 255", () => {
      assertBoxedError(
        () => list_to_binary(Type.list([Type.integer(256)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if list contains a negative integer", () => {
      assertBoxedError(
        () => list_to_binary(Type.list([Type.integer(-1)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if improper list has a non-binary tail", () => {
      assertBoxedError(
        () =>
          list_to_binary(
            Type.improperList([
              Type.integer(1),
              Type.integer(2),
              Type.atom("abc"),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("raises ArgumentError if list contains a non-byte-aligned bitstring", () => {
      assertBoxedError(
        () =>
          list_to_binary(
            Type.list([
              Type.bitstring([
                Type.bitstringSegment(Type.integer(1), {
                  type: "integer",
                  size: Type.integer(3),
                }),
              ]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("deeply nested iolist", () => {
      const result = list_to_binary(
        deepIolistFixture({leaf: Type.list([Type.integer(3)])}),
      );

      const expected = Bitstring.fromBytes([
        ...Array(DEEP_NESTING).fill(1),
        3,
        ...Array(DEEP_NESTING).fill(2),
      ]);

      assert.isTrue(Interpreter.isStrictlyEqual(result, expected));
    });

    it("raises ArgumentError if a deeply nested iolist has an invalid byte at the bottom", () => {
      const iolist = deepIolistFixture({leaf: Type.list([Type.integer(256)])});

      assertBoxedError(
        () => list_to_binary(iolist),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iolist term"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["list_to_binary/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_binary", Type.list([Type.atom("abc")])),
      ]);
    });

    describe("client-only behaviour", () => {
      it("replaces a lone surrogate with U+FFFD in the text of a list's only binary", () => {
        const result = list_to_binary(
          Type.list([Bitstring.fromText("a\ud800")]),
        );

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });

      it("replaces a lone surrogate with U+FFFD in the text of a nested list's only binary", () => {
        const result = list_to_binary(
          Type.list([
            Type.list(),
            Type.list([Type.list([Bitstring.fromText("a\ud800")])]),
          ]),
        );

        assert.equal(Bitstring.toText(result), "a\ufffd");
      });
    });
  });

  // Note: due to practical reasons the behaviour of the client version is inconsistent with the server version.
  // The client version works exactly the same as list_to_atom/1.
  describe("list_to_existing_atom/1", () => {
    const testedFun = Erlang["list_to_existing_atom/1"];

    it("delegates to list_to_atom/1", () => {
      const randomStr = `${Math.random()}`;
      const codePoints = Type.charlist(randomStr);

      const result = testedFun(codePoints);
      const expected = Erlang["list_to_atom/1"](codePoints);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if list contains a surrogate code point", () => {
      assertBoxedError(
        () => testedFun(Type.list([Type.integer(0xd800)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of characters"),
      );
    });
  });

  describe("list_to_float/1", () => {
    const list_to_float = Erlang["list_to_float/1"];

    it("positive float without sign in decimal notation", () => {
      // ~c"1.23" = [49, 46, 50, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(1.23));
    });

    it("positive float with sign in decimal notation", () => {
      // ~c"+1.23" = [43, 49, 46, 50, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(43),
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(1.23));
    });

    it("negative float in decimal notation", () => {
      // ~c"-1.23" = [45, 49, 46, 50, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(45),
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(-1.23));
    });

    it("unsigned zero float in decimal notation", () => {
      // ~c"0.0" = [48, 46, 48]
      const result = list_to_float(
        Type.list([Type.integer(48), Type.integer(46), Type.integer(48)]),
      );

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("signed positive zero float in decimal notation", () => {
      // ~c"+0.0" = [43, 48, 46, 48]
      const result = list_to_float(
        Type.list([
          Type.integer(43),
          Type.integer(48),
          Type.integer(46),
          Type.integer(48),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("signed negative zero float in decimal notation", () => {
      // ~c"-0.0" = [45, 48, 46, 48]
      const result = list_to_float(
        Type.list([
          Type.integer(45),
          Type.integer(48),
          Type.integer(46),
          Type.integer(48),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("positive float in scientific notation", () => {
      // ~c"1.23456e+3" = [49, 46, 50, 51, 52, 53, 54, 101, 43, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
          Type.integer(52),
          Type.integer(53),
          Type.integer(54),
          Type.integer(101),
          Type.integer(43),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(1234.56));
    });

    it("negative float in scientific notation", () => {
      // ~c"-1.23456e+3" = [45, 49, 46, 50, 51, 52, 53, 54, 101, 43, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(45),
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
          Type.integer(52),
          Type.integer(53),
          Type.integer(54),
          Type.integer(101),
          Type.integer(43),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(-1234.56));
    });

    it("unsigned zero float in scientific notation", () => {
      // ~c"0.0e+1" = [48, 46, 48, 101, 43, 49]
      const result = list_to_float(
        Type.list([
          Type.integer(48),
          Type.integer(46),
          Type.integer(48),
          Type.integer(101),
          Type.integer(43),
          Type.integer(49),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(0.0));
    });

    it("signed positive zero float in scientific notation", () => {
      // ~c"+0.0e+1" = [43, 48, 46, 48, 101, 43, 49]
      const result = list_to_float(
        Type.list([
          Type.integer(43),
          Type.integer(48),
          Type.integer(46),
          Type.integer(48),
          Type.integer(101),
          Type.integer(43),
          Type.integer(49),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(+0.0));
    });

    it("signed negative zero float in scientific notation", () => {
      // ~c"-0.0e+1" = [45, 48, 46, 48, 101, 43, 49]
      const result = list_to_float(
        Type.list([
          Type.integer(45),
          Type.integer(48),
          Type.integer(46),
          Type.integer(48),
          Type.integer(101),
          Type.integer(43),
          Type.integer(49),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(-0.0));
    });

    it("with leading zeros", () => {
      // ~c"00012.34" = [48, 48, 48, 49, 50, 46, 51, 52]
      const result = list_to_float(
        Type.list([
          Type.integer(48),
          Type.integer(48),
          Type.integer(48),
          Type.integer(49),
          Type.integer(50),
          Type.integer(46),
          Type.integer(51),
          Type.integer(52),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(12.34));
    });

    it("uppercase scientific notation", () => {
      // ~c"1.23456E3" = [49, 46, 50, 51, 52, 53, 54, 69, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
          Type.integer(52),
          Type.integer(53),
          Type.integer(54),
          Type.integer(69),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(1234.56));
    });

    it("negative exponent", () => {
      // ~c"1.23e-3" = [49, 46, 50, 51, 101, 45, 51]
      const result = list_to_float(
        Type.list([
          Type.integer(49),
          Type.integer(46),
          Type.integer(50),
          Type.integer(51),
          Type.integer(101),
          Type.integer(45),
          Type.integer(51),
        ]),
      );

      assert.deepStrictEqual(result, Type.float(0.00123));
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => list_to_float(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is an improper list", () => {
      assertBoxedError(
        () =>
          list_to_float(
            Type.improperList([
              Type.integer(49),
              Type.integer(46),
              Type.integer(50),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if list contains non-integer element", () => {
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([Type.integer(49), Type.atom("abc"), Type.integer(51)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("positive integer", () => {
      // ~c"123" = [49, 50, 51]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([Type.integer(49), Type.integer(50), Type.integer(51)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("negative integer", () => {
      // ~c"-123" = [45, 49, 50, 51]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(45),
              Type.integer(49),
              Type.integer(50),
              Type.integer(51),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("zero integer", () => {
      // ~c"0" = [48]
      assertBoxedError(
        () => list_to_float(Type.list([Type.integer(48)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with underscore", () => {
      // ~c"1_000.5" = [49, 95, 48, 48, 48, 46, 53]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(49),
              Type.integer(95),
              Type.integer(48),
              Type.integer(48),
              Type.integer(48),
              Type.integer(46),
              Type.integer(53),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("invalid float format", () => {
      // ~c"12.3.4" = [49, 50, 46, 51, 46, 52]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(49),
              Type.integer(50),
              Type.integer(46),
              Type.integer(51),
              Type.integer(46),
              Type.integer(52),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("non-numeric text", () => {
      // ~c"abc" = [97, 98, 99]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([Type.integer(97), Type.integer(98), Type.integer(99)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("empty input", () => {
      assertBoxedError(
        () => list_to_float(Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("decimal point only", () => {
      // ~c"." = [46]
      assertBoxedError(
        () => list_to_float(Type.list([Type.integer(46)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with leading dot", () => {
      // ~c".5" = [46, 53]
      assertBoxedError(
        () => list_to_float(Type.list([Type.integer(46), Type.integer(53)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing dot", () => {
      // ~c"5." = [53, 46]
      assertBoxedError(
        () => list_to_float(Type.list([Type.integer(53), Type.integer(46)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("scientific notation without the fractional part", () => {
      // ~c"3e10" = [51, 101, 49, 48]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(51),
              Type.integer(101),
              Type.integer(49),
              Type.integer(48),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing exponent marker", () => {
      // ~c"2e" = [50, 101]
      assertBoxedError(
        () => list_to_float(Type.list([Type.integer(50), Type.integer(101)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with leading whitespace", () => {
      // ~c" 12.3" = [32, 49, 50, 46, 51]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(32),
              Type.integer(49),
              Type.integer(50),
              Type.integer(46),
              Type.integer(51),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with trailing whitespace", () => {
      // ~c"12.3 " = [49, 50, 46, 51, 32]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(49),
              Type.integer(50),
              Type.integer(46),
              Type.integer(51),
              Type.integer(32),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("with multiple exponent markers", () => {
      // ~c"1e2e3" = [49, 101, 50, 101, 51]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(49),
              Type.integer(101),
              Type.integer(50),
              Type.integer(101),
              Type.integer(51),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("Infinity text", () => {
      // ~c"Infinity" = [73, 110, 102, 105, 110, 105, 116, 121]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(73),
              Type.integer(110),
              Type.integer(102),
              Type.integer(105),
              Type.integer(110),
              Type.integer(105),
              Type.integer(116),
              Type.integer(121),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("hex-style JS float", () => {
      // ~c"0x1.fp2" = [48, 120, 49, 46, 102, 112, 50]
      assertBoxedError(
        () =>
          list_to_float(
            Type.list([
              Type.integer(48),
              Type.integer(120),
              Type.integer(49),
              Type.integer(46),
              Type.integer(102),
              Type.integer(112),
              Type.integer(50),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("positive text above the max float", () => {
      const input = Type.charlist("1.0e400");

      assertBoxedError(
        () => list_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("negative text above the max float", () => {
      const input = Type.charlist("-1.0e400");

      assertBoxedError(
        () => list_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    it("float that rounds past the max float", () => {
      const input = Type.charlist("1.7976931348623159e308");

      assertBoxedError(
        () => list_to_float(input),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a float"),
      );
    });

    // Boundary check, passes without the overflow fix: the text just below overflow gives the max float.
    it("float that rounds to the max float", () => {
      const input = Type.charlist("1.7976931348623158e308");
      const result = list_to_float(input);

      assert.deepStrictEqual(result, Type.float(1.7976931348623157e308));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["list_to_float/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_float", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("list_to_pid/1", () => {
    const fun = Erlang["list_to_pid/1"];

    const charlist = (text) => Bitstring.toCodepoints(Type.bitstring(text));

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("valid textual representation of PID", () => {
      // ~c"<0.11.222>"
      const list = Type.list([
        Type.integer(60),
        Type.integer(48),
        Type.integer(46),
        Type.integer(49),
        Type.integer(49),
        Type.integer(46),
        Type.integer(50),
        Type.integer(50),
        Type.integer(50),
        Type.integer(62),
      ]);

      const result = fun(list);
      const expected = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("textual representation of the init process PID", () => {
      const result = fun(charlist("<0.0.0>"));

      assert.deepStrictEqual(result, ERTS.INIT_PID);
    });

    it("textual representation of a server node PID", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = fun(charlist("<1.11.222>"));
      const expected = Type.pid("server1", [11, 222, 5]);

      assert.deepStrictEqual(result, expected);
    });

    it("reads back what pid_to_list/1 writes for a server node PID", () => {
      const pid = Type.pid("server1", [11, 222, 5]);
      const result = fun(Erlang["pid_to_list/1"](pid));

      assert.isTrue(Interpreter.isStrictlyEqual(result, pid));
    });

    it("largest numbers", () => {
      const result = fun(charlist("<0.268435455.4294967295>"));

      const expected = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        268435455,
        4294967295,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("numbers that wrap around at 64 bits", () => {
      const result = fun(
        charlist("<0.18446744073709551627.18446744073709551838>"),
      );

      const expected = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("local incarnation ID that wraps around at 64 bits", () => {
      const result = fun(charlist("<18446744073709551616.11.222>"));
      const expected = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("largest numbers of a server node PID", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = fun(charlist("<1.4294967295.4294967295>"));
      const expected = Type.pid("server1", [4294967295, 4294967295, 5]);

      assert.deepStrictEqual(result, expected);
    });

    it("numbers of a server node PID that wrap around at 32 bits", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = fun(charlist("<1.4294967307.4294967518>"));
      const expected = Type.pid("server1", [11, 222, 5]);

      assert.deepStrictEqual(result, expected);
    });

    it("64 characters", () => {
      const result = fun(charlist(`<0.11.${"0".repeat(54)}222>`));
      const expected = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("too large ID", () => {
      assertBoxedError(
        () => fun(charlist("<0.268435456.222>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("too large serial", () => {
      assertBoxedError(
        () => fun(charlist("<0.11.4294967296>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("over 64 characters", () => {
      assertBoxedError(
        () => fun(charlist(`<0.11.${"0".repeat(55)}222>`)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("non-existent local incarnation ID", () => {
      assertBoxedError(
        () => fun(charlist("<999.11.222>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("invalid textual representation of PID", () => {
      // ~c"<0.11>"
      const list = Type.list([
        Type.integer(60),
        Type.integer(48),
        Type.integer(46),
        Type.integer(49),
        Type.integer(49),
        Type.integer(62),
      ]);

      assertBoxedError(
        () => fun(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("not a list", () => {
      assertBoxedError(
        () => fun(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("improper list", () => {
      const list = Type.improperList([
        Type.integer(60),
        Type.integer(48),
        Type.integer(46),
        Type.integer(49),
        Type.integer(46),
        Type.integer(50),
        Type.integer(62),
      ]);

      assertBoxedError(
        () => fun(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("a list that contains a non-integer", () => {
      const list = Type.list([
        Type.integer(60),
        Type.atom("abc"),
        Type.integer(46),
      ]);

      assertBoxedError(
        () => fun(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("a list that contains an invalid codepoint", () => {
      const list = Type.list([
        Type.integer(60),
        Type.integer(255),
        Type.integer(46),
      ]);

      assertBoxedError(
        () => fun(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("a list that contains a surrogate", () => {
      const list = Type.list([
        Type.integer(60),
        Type.integer(0xd800),
        Type.integer(46),
      ]);

      assertBoxedError(
        () => fun(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a pid"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["list_to_pid/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_pid", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("list_to_port/1", () => {
    const list_to_port = Erlang["list_to_port/1"];

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("valid textual representation of port", () => {
      const result = list_to_port(Type.charlist("#Port<0.11>"));
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        11,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("textual representation of a server node port", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = list_to_port(Type.charlist("#Port<1.11>"));
      const expected = Type.port("server1", [11, 5]);

      assert.deepStrictEqual(result, expected);
    });

    it("reads back what port_to_list/1 writes for a server node port", () => {
      // The client's node with another creation counts as another node.
      const nodes = [
        [ERTS.nodeTable.CLIENT_NODE, 1],
        ["server1", 5],
      ];

      for (const [node, creation] of nodes) {
        const port = Type.port(node, [11, creation]);
        const result = list_to_port(Erlang["port_to_list/1"](port));

        assert.deepStrictEqual(result, port);
      }
    });

    it("ID over 2^53", () => {
      const result = list_to_port(Type.charlist("#Port<0.9007199254740993>"));
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        9007199254740993n,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("largest ID", () => {
      const result = list_to_port(
        Type.charlist("#Port<0.1152921504606846975>"),
      );
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        1152921504606846975n,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("ID that wraps around at 64 bits", () => {
      const result = list_to_port(
        Type.charlist("#Port<0.18446744073709551621>"),
      );
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        5,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("local incarnation ID that wraps around at 32 bits", () => {
      const result = list_to_port(Type.charlist("#Port<4294967296.5>"));
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        5,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("38 characters", () => {
      const result = list_to_port(Type.charlist(`#Port<0.${"0".repeat(28)}5>`));
      const expected = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        5,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("over 38 characters", () => {
      assertBoxedError(
        () => list_to_port(Type.charlist(`#Port<0.${"0".repeat(29)}5>`)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("too large ID", () => {
      assertBoxedError(
        () => list_to_port(Type.charlist("#Port<0.1152921504606846976>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("ID over 60 bits of a server node port", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = list_to_port(
        Type.charlist("#Port<1.18446744073709551615>"),
      );
      const expected = Type.port("server1", [18446744073709551615n, 5]);

      assert.deepStrictEqual(result, expected);
    });

    it("non-existent local incarnation ID", () => {
      assertBoxedError(
        () => list_to_port(Type.charlist("#Port<999.5>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("invalid textual representation of port", () => {
      const texts = [
        "",
        "#Port<0>",
        "#Port<0.>",
        "#Port<.5>",
        "#Port<0.5.6>",
        "#Port<0.-5>",
        "#Port<0.5",
        "#Port<0.5>x",
        "x#Port<0.5>",
        "#port<0.5>",
      ];

      for (const text of texts) {
        assertBoxedError(
          () => list_to_port(Type.charlist(text)),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a textual representation of a port"),
        );
      }
    });

    it("not a list", () => {
      assertBoxedError(
        () => list_to_port(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("improper list", () => {
      assertBoxedError(
        () =>
          list_to_port(
            Type.improperList([
              Type.integer(35),
              Type.integer(80),
              Type.integer(111),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("a list that contains a non-integer", () => {
      assertBoxedError(
        () =>
          list_to_port(
            Type.list([Type.integer(35), Type.atom("abc"), Type.integer(80)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("a list that contains an invalid codepoint", () => {
      assertBoxedError(
        () =>
          list_to_port(
            Type.list([Type.integer(35), Type.integer(255), Type.integer(80)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("a list that contains a surrogate", () => {
      assertBoxedError(
        () =>
          list_to_port(
            Type.list([
              Type.integer(35),
              Type.integer(0xd800),
              Type.integer(80),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a port"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        list_to_port(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_port", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("list_to_ref/1", () => {
    const list_to_ref = Erlang["list_to_ref/1"];

    const charlist = (text) => Bitstring.toCodepoints(Type.bitstring(text));

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("valid textual representation of reference for local node", () => {
      // prettier-ignore
      // ~c"#Ref<0.1.2.3>"
      const list = Type.list([
        Type.integer(35),  // #
        Type.integer(82),  // R
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(60),  // <
        Type.integer(48),  // 0
        Type.integer(46),  // .
        Type.integer(49),  // 1
        Type.integer(46),  // .
        Type.integer(50),  // 2
        Type.integer(46),  // .
        Type.integer(51),  // 3
        Type.integer(62),  // >
      ]);

      const result = list_to_ref(list);
      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 1],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("valid textual representation of reference for remote node", () => {
      // First create a server node mapping
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      // prettier-ignore
      // ~c"#Ref<1.111.222.333>"
      const list = Type.list([
        Type.integer(35),  // #
        Type.integer(82),  // R
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(60),  // <
        Type.integer(49),  // 1
        Type.integer(46),  // .
        Type.integer(49),  // 1
        Type.integer(49),  // 1
        Type.integer(49),  // 1
        Type.integer(46),  // .
        Type.integer(50),  // 2
        Type.integer(50),  // 2
        Type.integer(50),  // 2
        Type.integer(46),  // .
        Type.integer(51),  // 3
        Type.integer(51),  // 3
        Type.integer(51),  // 3
        Type.integer(62),  // >
      ]);

      const result = list_to_ref(list);
      const expected = Type.reference("server1", 5, [333, 222, 111]);

      assert.deepStrictEqual(result, expected);
    });

    it("largest numbers", () => {
      const result = list_to_ref(
        charlist("#Ref<0.4294967295.4294967295.4294967295>"),
      );

      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [4294967295, 4294967295, 4294967295],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("largest first number after the node", () => {
      const result = list_to_ref(charlist("#Ref<0.4294967295.2.3>"));

      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 4294967295],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("numbers that wrap around at 64 bits", () => {
      const result = list_to_ref(charlist("#Ref<0.18446744073709551617.2.3>"));
      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 1],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("local incarnation ID that wraps around at 64 bits", () => {
      const result = list_to_ref(charlist("#Ref<18446744073709551616.1.2.3>"));
      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 1],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("reads back what ref_to_list/1 writes for a reference with the largest numbers", () => {
      const ref = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [4294967295, 4294967295, 4294967295],
      );

      const result = list_to_ref(Erlang["ref_to_list/1"](ref));

      assert.deepStrictEqual(result, ref);
    });

    it("71 characters", () => {
      const result = list_to_ref(charlist(`#Ref<0.1.2.${"0".repeat(58)}3>`));
      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 1],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("too large first number after the node", () => {
      assertBoxedError(
        () => list_to_ref(charlist("#Ref<0.4294967296.2.3>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("too large second number after the node", () => {
      assertBoxedError(
        () => list_to_ref(charlist("#Ref<0.1.4294967296.3>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("too large third number after the node", () => {
      assertBoxedError(
        () => list_to_ref(charlist("#Ref<0.1.2.4294967296>")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("over 71 characters", () => {
      assertBoxedError(
        () => list_to_ref(charlist(`#Ref<0.1.2.${"0".repeat(59)}3>`)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("reads back what ref_to_list/1 writes for each number of ID words of another node", () => {
      // The client's node with another creation counts as another node.
      const nodes = [
        [ERTS.nodeTable.CLIENT_NODE, 1],
        ["server1", 5],
      ];

      for (const [node, creation] of nodes) {
        for (let count = 1; count <= 5; count++) {
          const idWords = [4294967295, 4, 3, 2, 1].slice(0, count);
          const ref = Type.reference(node, creation, idWords);
          const result = list_to_ref(Erlang["ref_to_list/1"](ref));

          assert.deepStrictEqual(result, ref);
        }
      }
    });

    it("own reference with 5 ID words keeps the first 3 of them", () => {
      const result = list_to_ref(charlist("#Ref<0.11.10.9.0.7>"));
      const expected = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [7, 0, 9],
      );

      assert.deepStrictEqual(result, expected);
    });

    it("own reference with 1, 2 or 4 ID words", () => {
      for (const text of ["#Ref<0.7>", "#Ref<0.8.7>", "#Ref<0.10.9.0.7>"]) {
        assertBoxedError(
          () => list_to_ref(charlist(text)),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "not a textual representation of a reference",
          ),
        );
      }
    });

    it("gives the original object for the reference of an ETS table", () => {
      const ref = ERTS.etsTables.create({
        heir: null,
        isNamed: false,
        keypos: 1,
        name: Type.atom("my_table"),
        protection: "protected",
        type: "set",
      }).id;

      const otherRef = ERTS.uniqueReference();

      try {
        assert.strictEqual(list_to_ref(Erlang["ref_to_list/1"](ref)), ref);

        ERTS.etsTables.delete(ERTS.etsTables.find(ref, "write"));
        assert.strictEqual(list_to_ref(Erlang["ref_to_list/1"](ref)), ref);

        const result = list_to_ref(Erlang["ref_to_list/1"](otherRef));
        assert.deepStrictEqual(result, otherRef);
        assert.notStrictEqual(result, otherRef);
      } finally {
        ERTS.etsTables.reset();
      }
    });

    it("reference of a server node with 5 ID words", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      const result = list_to_ref(charlist("#Ref<1.1.2.3.4.5>"));
      const expected = Type.reference("server1", 5, [5, 4, 3, 2, 1]);

      assert.deepStrictEqual(result, expected);
    });

    it("too many numbers", () => {
      ERTS.nodeTable.getLocalIncarnationId("server1", 5);

      for (const text of ["#Ref<0.1.2.3.4.5.6>", "#Ref<1.1.2.3.4.5.6>"]) {
        assertBoxedError(
          () => list_to_ref(charlist(text)),
          "ArgumentError",
          buildArgumentErrorMsg(
            1,
            "not a textual representation of a reference",
          ),
        );
      }
    });

    it("invalid textual representation of reference (missing parts)", () => {
      // prettier-ignore
      // ~c"#Ref<0>"
      const list = Type.list([
        Type.integer(35),  // #
        Type.integer(82),  // R
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(60),  // <
        Type.integer(48),  // 0
        Type.integer(62),  // >
      ]);

      assertBoxedError(
        () => list_to_ref(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("non-existent local incarnation ID", () => {
      // prettier-ignore
      // ~c"#Ref<999.1.2.3>"
      const list = Type.list([
        Type.integer(35),  // #
        Type.integer(82),  // R
        Type.integer(101), // e
        Type.integer(102), // f
        Type.integer(60),  // <
        Type.integer(57),  // 9
        Type.integer(57),  // 9
        Type.integer(57),  // 9
        Type.integer(46),  // .
        Type.integer(49),  // 1
        Type.integer(46),  // .
        Type.integer(50),  // 2
        Type.integer(46),  // .
        Type.integer(51),  // 3
        Type.integer(62),  // >
      ]);

      assertBoxedError(
        () => list_to_ref(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("not a list", () => {
      assertBoxedError(
        () => list_to_ref(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("not a proper list", () => {
      const arg = Type.improperList([Type.integer(123), Type.integer(124)]);

      assertBoxedError(
        () => list_to_ref(arg),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("a list that contains a non-integer", () => {
      const list = Type.list([
        Type.integer(36), // $
        Type.atom("abc"),
        Type.integer(82), // R
      ]);

      assertBoxedError(
        () => list_to_ref(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("a list that contains an invalid codepoint", () => {
      // prettier-ignore
      const list = Type.list([
        Type.integer(36),  // $
        Type.integer(255),
        Type.integer(82),  // R
      ]);

      assertBoxedError(
        () => list_to_ref(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });

    it("a list that contains a surrogate", () => {
      // prettier-ignore
      const list = Type.list([
        Type.integer(36),  // $
        Type.integer(0xd800),
        Type.integer(82),  // R
      ]);

      assertBoxedError(
        () => list_to_ref(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a textual representation of a reference"),
      );
    });
  });

  describe("list_to_tuple/1", () => {
    const list_to_tuple = Erlang["list_to_tuple/1"];

    it("non-empty list", () => {
      const data = [Type.integer(1), Type.integer(2), Type.integer(3)];
      const list = Type.list(data);

      const result = list_to_tuple(list);
      const expected = Type.tuple(data);

      assert.deepStrictEqual(result, expected);
    });

    it("empty list", () => {
      const result = list_to_tuple(Type.list());

      assert.deepStrictEqual(result, Type.tuple());
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => list_to_tuple(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is an improper list", () => {
      const list = Type.improperList([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assertBoxedError(
        () => list_to_tuple(list),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["list_to_tuple/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("list_to_tuple", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("localtime/0", () => {
    const localtime = Erlang["localtime/0"];

    it("returns a tuple with date and time", () => {
      // Type checks

      const result = localtime();
      assert.isTrue(Type.isTuple(result));
      assert.strictEqual(Type.tupleSize(result), 2);

      const date = Type.tupleGet(result, 0);
      assert.isTrue(Type.isTuple(date));
      assert.strictEqual(Type.tupleSize(date), 3);

      const [year, month, day] = Type.tupleToArray(date);
      assert.isTrue(Type.isInteger(year));
      assert.isTrue(Type.isInteger(month));
      assert.isTrue(Type.isInteger(day));

      const time = Type.tupleGet(result, 1);
      assert.isTrue(Type.isTuple(time));
      assert.strictEqual(Type.tupleSize(time), 3);

      const [hour, minute, second] = Type.tupleToArray(time);
      assert.isTrue(Type.isInteger(hour));
      assert.isTrue(Type.isInteger(minute));
      assert.isTrue(Type.isInteger(second));

      // Range checks
      assert.isAtLeast(Type.integerToBigInt(year), 1970n);
      assert.isAtMost(Type.integerToBigInt(year), 2100n);
      assert.isAtLeast(Type.integerToBigInt(month), 1n);
      assert.isAtMost(Type.integerToBigInt(month), 12n);
      assert.isAtLeast(Type.integerToBigInt(day), 1n);
      assert.isAtMost(Type.integerToBigInt(day), 31n);
      assert.isAtLeast(Type.integerToBigInt(hour), 0n);
      assert.isAtMost(Type.integerToBigInt(hour), 23n);
      assert.isAtLeast(Type.integerToBigInt(minute), 0n);
      assert.isAtMost(Type.integerToBigInt(minute), 59n);
      assert.isAtLeast(Type.integerToBigInt(second), 0n);
      assert.isAtMost(Type.integerToBigInt(second), 59n);
    });

    describe("client-only behaviour", () => {
      const withClock = (nanoseconds, timeZone, fun) => {
        const originalSystemTime = Erlang_Os["system_time/0"];
        const originalTimeZone = process.env.TZ;

        try {
          Erlang_Os["system_time/0"] = () => Type.integer(nanoseconds);
          process.env.TZ = timeZone;

          return fun();
        } finally {
          Erlang_Os["system_time/0"] = originalSystemTime;

          if (originalTimeZone === undefined) {
            delete process.env.TZ;
          } else {
            process.env.TZ = originalTimeZone;
          }
        }
      };

      it("converts the system time to the local time zone", () => {
        const result = withClock(
          1_700_000_000_123_456_789n,
          "Europe/Warsaw",
          localtime,
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.tuple([
              Type.integer(2023),
              Type.integer(11),
              Type.integer(14),
            ]),
            Type.tuple([Type.integer(23), Type.integer(13), Type.integer(20)]),
          ]),
        );
      });
    });
  });

  describe("localtime_to_universaltime/2", () => {
    const localtime_to_universaltime = Erlang["localtime_to_universaltime/2"];

    const datetime = (year, month, day, hour, minute, second) =>
      Type.tuple([
        Type.tuple([
          Type.integer(year),
          Type.integer(month),
          Type.integer(day),
        ]),
        Type.tuple([
          Type.integer(hour),
          Type.integer(minute),
          Type.integer(second),
        ]),
      ]);

    it("raises ArgumentError if the year is below 1902", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(1901, 12, 31, 23, 59, 59),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the year is above 2147483646", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2147483647, 1, 1, 0, 0, 0),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the month is out of range", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2023, 13, 1, 0, 0, 0),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the day doesn't exist", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2023, 2, 29, 0, 0, 0),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the hour is 24", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2023, 1, 1, 24, 0, 0),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the minute is 60", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2023, 1, 1, 0, 60, 0),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the second is 60", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2023, 1, 1, 0, 0, 60),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the first argument is not a tuple", () => {
      assertBoxedError(
        () => localtime_to_universaltime(atomA, Type.atom("undefined")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the first argument has the wrong shape", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            Type.tuple([Type.tuple([Type.integer(2023), integer1, integer1])]),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the date has the wrong shape", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1]),
              Type.tuple([integer0, integer0, integer0]),
            ]),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the time has the wrong shape", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1, integer1]),
              Type.tuple([integer0, integer0]),
            ]),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if an element is not an integer", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1, integer1]),
              Type.tuple([integer0, integer0, float1]),
            ]),
            Type.atom("undefined"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid local time"),
      );
    });

    it("raises ArgumentError if the flag is a different atom", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("nil"),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not 'true', 'false', or 'undefined'"),
      );
    });

    it("raises ArgumentError if the flag is not an atom", () => {
      assertBoxedError(
        () =>
          localtime_to_universaltime(datetime(2026, 7, 15, 12, 0, 0), integer1),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not 'true', 'false', or 'undefined'"),
      );
    });

    it("raises ArgumentError if both arguments are invalid", () => {
      assertBoxedError(
        () => localtime_to_universaltime(atomA, atomB),
        "ArgumentError",
        "errors were found at the given arguments:\n\n  * 1st argument: not a valid local time\n  * 2nd argument: not 'true', 'false', or 'undefined'\n",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["localtime_to_universaltime/2"](atomA, atomB);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("localtime_to_universaltime", Type.list([atomA, atomB])),
      ]);
    });

    describe("client-only behaviour", () => {
      const withTimeZone = (timeZone, fun) => {
        const originalTimeZone = process.env.TZ;

        try {
          process.env.TZ = timeZone;

          return fun();
        } finally {
          if (originalTimeZone === undefined) {
            delete process.env.TZ;
          } else {
            process.env.TZ = originalTimeZone;
          }
        }
      };

      it("Europe/Warsaw: in summer with undefined flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 10, 0, 0));
      });

      it("Europe/Warsaw: in summer with true flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 10, 0, 0));
      });

      it("Europe/Warsaw: in summer with false flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 11, 0, 0));
      });

      it("Europe/Warsaw: in winter with undefined flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 1, 15, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 11, 0, 0));
      });

      it("Europe/Warsaw: in winter with true flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 1, 15, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 10, 0, 0));
      });

      it("Europe/Warsaw: in winter with false flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 1, 15, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 11, 0, 0));
      });

      it("Europe/Warsaw: skipped time with undefined flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 3, 29, 2, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 3, 29, 1, 30, 0));
      });

      it("Europe/Warsaw: skipped time with true flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 3, 29, 2, 30, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 3, 29, 0, 30, 0));
      });

      it("Europe/Warsaw: skipped time with false flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 3, 29, 2, 30, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 3, 29, 1, 30, 0));
      });

      it("Europe/Warsaw: repeated time with undefined flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 10, 25, 2, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 10, 25, 0, 30, 0));
      });

      it("Europe/Warsaw: repeated time with true flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 10, 25, 2, 30, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 10, 25, 0, 30, 0));
      });

      it("Europe/Warsaw: repeated time with false flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2026, 10, 25, 2, 30, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 10, 25, 1, 30, 0));
      });

      it("Europe/Warsaw: true flag in a year without DST", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(1970, 7, 1, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(1970, 7, 1, 10, 0, 0));
      });

      it("Europe/Warsaw: local mean time", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(1910, 7, 1, 13, 24, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(1910, 7, 1, 12, 0, 0));
      });

      it("Europe/Warsaw: universal date in the previous year", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2027, 1, 1, 0, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 12, 31, 23, 30, 0));
      });

      it("Europe/Warsaw: highest year with undefined flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2147483646, 7, 15, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2147483646, 7, 15, 10, 0, 0));
      });

      it("Europe/Warsaw: highest year with false flag", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(2147483646, 7, 15, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2147483646, 7, 15, 11, 0, 0));
      });

      it("Europe/Warsaw: first year with the year shift", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          localtime_to_universaltime(
            datetime(10000, 1, 1, 0, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(9999, 12, 31, 23, 30, 0));
      });

      it("America/New_York: skipped time", () => {
        const result = withTimeZone("America/New_York", () =>
          localtime_to_universaltime(
            datetime(2026, 3, 8, 2, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 3, 8, 7, 30, 0));
      });

      it("America/New_York: repeated time", () => {
        const result = withTimeZone("America/New_York", () =>
          localtime_to_universaltime(
            datetime(2026, 11, 1, 1, 30, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 11, 1, 5, 30, 0));
      });

      it("America/New_York: last year without the year shift", () => {
        const result = withTimeZone("America/New_York", () =>
          localtime_to_universaltime(
            datetime(9999, 12, 31, 21, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(10000, 1, 1, 2, 0, 0));
      });

      it("Australia/Sydney: in summer with false flag", () => {
        const result = withTimeZone("Australia/Sydney", () =>
          localtime_to_universaltime(
            datetime(2026, 1, 15, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 2, 0, 0));
      });

      it("Australia/Sydney: in winter with true flag", () => {
        const result = withTimeZone("Australia/Sydney", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 1, 0, 0));
      });

      it("Asia/Tokyo: with undefined flag", () => {
        const result = withTimeZone("Asia/Tokyo", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 1, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 1, 3, 0, 0));
      });

      it("Asia/Tokyo: with false flag", () => {
        const result = withTimeZone("Asia/Tokyo", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 1, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 1, 3, 0, 0));
      });

      it("Asia/Tokyo: true flag is ignored when there is no DST around the date", () => {
        const result = withTimeZone("Asia/Tokyo", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 1, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 1, 3, 0, 0));
      });

      it("Africa/Lagos: true flag is ignored in a zone with only standard offset changes", () => {
        const result = withTimeZone("Africa/Lagos", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 11, 0, 0));
      });

      it("America/Mexico_City: past DST date with true flag", () => {
        const result = withTimeZone("America/Mexico_City", () =>
          localtime_to_universaltime(
            datetime(2022, 7, 1, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2022, 7, 1, 17, 0, 0));
      });

      it("America/Mexico_City: past DST date with false flag", () => {
        const result = withTimeZone("America/Mexico_City", () =>
          localtime_to_universaltime(
            datetime(2022, 7, 1, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2022, 7, 1, 18, 0, 0));
      });

      it("America/Mexico_City: true flag after DST was abolished", () => {
        const result = withTimeZone("America/Mexico_City", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 1, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 1, 17, 0, 0));
      });

      it("America/Mexico_City: false flag after DST was abolished", () => {
        const result = withTimeZone("America/Mexico_City", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 1, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 1, 18, 0, 0));
      });

      it("Europe/Moscow: past DST date with undefined flag", () => {
        const result = withTimeZone("Europe/Moscow", () =>
          localtime_to_universaltime(
            datetime(2009, 7, 1, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2009, 7, 1, 8, 0, 0));
      });

      it("Europe/Moscow: past DST date with true flag", () => {
        const result = withTimeZone("Europe/Moscow", () =>
          localtime_to_universaltime(
            datetime(2009, 7, 1, 12, 0, 0),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2009, 7, 1, 8, 0, 0));
      });

      it("Europe/Moscow: past DST date with false flag", () => {
        const result = withTimeZone("Europe/Moscow", () =>
          localtime_to_universaltime(
            datetime(2009, 7, 1, 12, 0, 0),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2009, 7, 1, 9, 0, 0));
      });

      it("UTC: with undefined flag", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 34, 56),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 12, 34, 56));
      });

      it("UTC: with true flag", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 34, 56),
            Type.atom("true"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 12, 34, 56));
      });

      it("UTC: with false flag", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(2026, 7, 15, 12, 34, 56),
            Type.atom("false"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 12, 34, 56));
      });

      it("UTC: leap day", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(2024, 2, 29, 12, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(2024, 2, 29, 12, 0, 0));
      });

      it("UTC: lowest year", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(1902, 1, 1, 0, 0, 0),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(result, datetime(1902, 1, 1, 0, 0, 0));
      });

      it("UTC: highest datetime", () => {
        const result = withTimeZone("UTC", () =>
          localtime_to_universaltime(
            datetime(2147483646, 12, 31, 23, 59, 59),
            Type.atom("undefined"),
          ),
        );

        assertBoxedStrictEqual(
          result,
          datetime(2147483646, 12, 31, 23, 59, 59),
        );
      });
    });
  });

  describe("make_fun/3", () => {
    const make_fun = Erlang["make_fun/3"];

    const moduleText = "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1";
    const module = Type.alias(moduleText);

    it("creates a function capture from an Elixir module function with no args", () => {
      const result = make_fun(module, Type.atom("fun_0"), integer0);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "fun_0");
      assert.equal(result.arity, 0);

      const callResult = Interpreter.callAnonymousFunction(result, []);
      assert.deepStrictEqual(callResult, Type.integer(123));
    });

    it("creates a function capture from an Elixir module function with a single arg", () => {
      const result = make_fun(module, Type.atom("fun_1"), integer1);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "fun_1");
      assert.equal(result.arity, 1);

      const callResult = Interpreter.callAnonymousFunction(result, [
        Type.integer(9),
      ]);

      assert.deepStrictEqual(callResult, Type.integer(109));
    });

    it("creates a function capture from an Elixir module function with multiple args", () => {
      const result = make_fun(module, Type.atom("fun_2"), integer2);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "fun_2");
      assert.equal(result.arity, 2);

      const callResult = Interpreter.callAnonymousFunction(result, [
        Type.integer(3),
        Type.integer(4),
      ]);

      assert.deepStrictEqual(callResult, Type.integer(7));
    });

    it("creates a function capture from an Erlang module function", () => {
      const erlangModule = Type.atom("erlang");
      const result = make_fun(erlangModule, Type.atom("+"), integer2);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, ":erlang");
      assert.equal(result.capturedFunction, "+");
      assert.equal(result.arity, 2);

      const callResult = Interpreter.callAnonymousFunction(result, [
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(callResult, Type.integer(5));
    });

    it("creates a function capture with maximum arity 255", () => {
      const result = make_fun(module, Type.atom("fun_0"), Type.integer(255));

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "fun_0");
      assert.equal(result.arity, 255);
    });

    it("creates a function capture for a non-existent module", () => {
      const nonExistentModule = Type.alias("NonExistentModule");

      const result = make_fun(
        nonExistentModule,
        Type.atom("some_fun"),
        integer1,
      );

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, "NonExistentModule");
      assert.equal(result.capturedFunction, "some_fun");
      assert.equal(result.arity, 1);
    });

    it("creates a function capture for a non-existent function", () => {
      const result = make_fun(module, Type.atom("nonexistent_fun"), integer1);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "nonexistent_fun");
      assert.equal(result.arity, 1);
    });

    it("creates a function capture for a non-matching arity", () => {
      const result = make_fun(module, Type.atom("fun_1"), integer2);

      assert.isTrue(Type.isAnonymousFunction(result));
      assert.equal(result.capturedModule, moduleText);
      assert.equal(result.capturedFunction, "fun_1");
      assert.equal(result.arity, 2);
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => make_fun(integer123, Type.atom("fun_0"), integer0),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => make_fun(module, integer123, integer0),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not an integer", () => {
      assertBoxedError(
        () => make_fun(module, Type.atom("fun_0"), float2),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an integer"),
      );
    });

    it("raises ArgumentError if the third argument is a negative integer", () => {
      assertBoxedError(
        () => make_fun(module, Type.atom("fun_0"), Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(3, "out of range"),
      );
    });

    it("raises ArgumentError if the third argument exceeds maximum arity", () => {
      assertBoxedError(
        () => make_fun(module, Type.atom("fun_0"), Type.integer(256)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["make_fun/3"](Type.integer(1), Type.atom("f"), Type.integer(-1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "make_fun",
          Type.list([Type.integer(1), Type.atom("f"), Type.integer(-1)]),
        ),
      ]);
    });
  });

  describe("make_ref/0", () => {
    const make_ref = Erlang["make_ref/0"];

    it("generates a new reference", () => {
      const result = make_ref();

      assert.isTrue(Type.isReference(result));
      assert.strictEqual(result.node, ERTS.nodeTable.CLIENT_NODE);
    });
  });

  describe("make_tuple/2", () => {
    const make_tuple = Erlang["make_tuple/2"];

    it("creates tuple of the given size with all elements set to the given value", () => {
      const tuple = make_tuple(integer3, atomA);

      assert.deepStrictEqual(tuple, Type.tuple([atomA, atomA, atomA]));
    });

    it("creates an empty tuple when arity is zero", () => {
      const tuple = make_tuple(integer0, atomA);

      assert.deepStrictEqual(tuple, Type.tuple());
    });

    it("raises ArgumentError when arity is negative", () => {
      assertBoxedError(
        () => make_tuple(Type.integer(-1), atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError when arity is not an integer", () => {
      assertBoxedError(
        () => make_tuple(float2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError when arity is one past the max tuple size", () => {
      assertBoxedError(
        () => make_tuple(Type.integer(16_777_216), atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError when arity is past the max JavaScript array length", () => {
      assertBoxedError(
        () => make_tuple(Type.integer(10_000_000_000_000n), atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["make_tuple/2"](Type.atom("a"), Type.atom("x"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "make_tuple",
          Type.list([Type.atom("a"), Type.atom("x")]),
        ),
      ]);
    });
  });

  describe("map_get/2", () => {
    const map_get = Erlang["map_get/2"];

    it("returns the value associated with the given key if map contains the key", () => {
      const key = Type.atom("b");
      const value = Type.integer(2);

      const map = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [key, value],
      ]);

      assert.deepStrictEqual(map_get(key, map), value);
    });

    it("raises BadMapError if the second argument is not a map", () => {
      assertBoxedError(
        () => map_get(Type.atom("a"), Type.integer(1)),
        "BadMapError",
        buildBadMapErrorMsg(Type.integer(1)),
      );
    });

    it("raises KeyError if the map doesn't contain the given key", () => {
      const key = Type.atom("a");
      const map = Type.map();

      assertBoxedError(
        () => map_get(key, map),
        "KeyError",
        buildKeyErrorMsg(key, map),
      );
    });
  });

  describe("map_size/1", () => {
    const map_size = Erlang["map_size/1"];

    it("returns the number of items in the map", () => {
      const term = Type.map([
        [Type.atom("a"), Type.integer(1)],
        [Type.atom("b"), Type.integer(2)],
      ]);

      assert.deepStrictEqual(map_size(term), Type.integer(2));
    });

    it("raises BadMapError if the argument is not a map", () => {
      assertBoxedError(
        () => map_size(Type.atom("abc")),
        "BadMapError",
        buildBadMapErrorMsg(Type.atom("abc")),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        map_size(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("map_size", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("match_spec_test/3", () => {
    const match_spec_test = Erlang["match_spec_test/3"];

    const atomOk = Type.atom("ok");
    const atomTable = Type.atom("table");
    const atomY = Type.atom("y");
    const allVars = Type.atom("$$");
    const var1 = Type.atom("$1");
    const var2 = Type.atom("$2");

    const clause = (head, guards, body) => Type.tuple([head, guards, body]);

    const errorResult = (...texts) =>
      Type.tuple([
        Type.atom("error"),
        Type.list(
          texts.map((text) =>
            Type.tuple([Type.atom("error"), Type.charlist(text)]),
          ),
        ),
      ]);

    // A text is a string, taken as UTF-8, or an array of bytes. It's cut at 99 bytes, even in the
    // middle of a character.
    const termErrorResult = (...texts) =>
      Type.tuple([
        Type.atom("error"),
        Type.list(
          texts.map((text) => {
            const bytes =
              typeof text === "string"
                ? Array.from(new TextEncoder().encode(text))
                : text;

            return Type.tuple([
              Type.atom("error"),
              Type.list(bytes.slice(0, 99).map((byte) => Type.integer(byte))),
            ]);
          }),
        ),
      ]);

    const okResult = (result) =>
      Type.tuple([atomOk, result, Type.list(), Type.list()]);

    it("returns an error if the spec is not a list", () => {
      const result = match_spec_test(atomA, atomX, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match programs are not in a list."),
      );
    });

    it("returns an error if the spec is an empty list", () => {
      const result = match_spec_test(atomA, Type.list(), atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match programs are not in a list."),
      );
    });

    it("returns an error if the spec is not a proper list", () => {
      const spec = Type.improperList([
        clause(atomA, Type.list(), Type.list([atomOk])),
        atomY,
      ]);

      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match programs are not in a proper list."),
      );
    });

    it("returns an error if a clause is not a tuple of arity 3", () => {
      const spec = Type.list([
        clause(atomA, Type.list(), Type.list([atomOk])),
        Type.tuple([atomA, atomB]),
      ]);

      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match program part is not a tuple of arity 3."),
      );
    });

    it("returns an error if the guards are not a list", () => {
      const spec = Type.list([clause(atomA, atomX, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match expression is not a list."),
      );
    });

    it("returns an error if the guards are not a proper list", () => {
      const guards = Type.improperList([Type.boolean(true), atomX]);
      const spec = Type.list([clause(atomA, guards, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match expression is not a proper list."),
      );
    });

    it("returns an error if the body is not a proper list", () => {
      const body = Type.improperList([atomOk, atomX]);
      const spec = Type.list([clause(atomA, Type.list(), body)]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Match expression is not a proper list."),
      );
    });

    it("returns an error if the body is an empty list", () => {
      const spec = Type.list([clause(atomA, Type.list(), Type.list())]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Body clause does not return anything."),
      );
    });

    it("returns an error if the body is not a list", () => {
      const spec = Type.list([clause(atomA, Type.list(), atomX)]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Body clause does not return anything."),
      );
    });

    it("returns the errors of one clause in order", () => {
      const spec = Type.list([clause(atomA, atomX, atomY)]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult(
          "Match expression is not a list.",
          "Body clause does not return anything.",
        ),
      );
    });

    it("returns only the errors of the first clause that has errors", () => {
      const spec = Type.list([
        clause(atomA, Type.list(), atomX),
        clause(atomB, atomY, Type.list()),
      ]);

      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Body clause does not return anything."),
      );
    });

    it("returns the body result if the term matches a constant head", () => {
      const spec = Type.list([clause(atomA, Type.list(), Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomOk));
    });

    it("returns false if the term doesn't match a constant head", () => {
      const spec = Type.list([clause(atomA, Type.list(), Type.list([atomOk]))]);
      const result = match_spec_test(atomB, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("matches a term that is not a tuple against an underscore head", () => {
      const spec = Type.list([
        clause(Type.atom("_"), Type.list(), Type.list([atomOk])),
      ]);

      const result = match_spec_test(Type.list([atomA]), spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomOk));
    });

    it("returns the body result if the guard is true", () => {
      const guards = Type.list([Type.boolean(true)]);
      const spec = Type.list([clause(atomA, guards, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomOk));
    });

    it("returns false if the guard is false", () => {
      const guards = Type.list([Type.boolean(false)]);
      const spec = Type.list([clause(atomA, guards, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("returns the last expression of a body with several", () => {
      const body = Type.list([atomX, Type.integer(1), Type.bitstring("b")]);
      const spec = Type.list([clause(atomA, Type.list(), body)]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.bitstring("b")));
    });

    it("binds the variables of a tuple head", () => {
      const head = Type.tuple([var1, Type.atom("_"), atomB]);
      const spec = Type.list([clause(head, Type.list(), Type.list([var1]))]);
      const term = Type.tuple([atomA, atomX, atomB]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomA));
    });

    it("returns false if the term is a tuple of another size than the head", () => {
      const head = Type.tuple([var1]);
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const term = Type.tuple([atomA, atomB]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("matches a list head", () => {
      const head = Type.list([var1, var2]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.list([atomA, atomB]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([atomA, atomB])));
    });

    it("matches an improper list head", () => {
      const head = Type.improperList([var1, var2]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.improperList([atomA, atomB, atomC]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        okResult(Type.list([atomA, Type.improperList([atomB, atomC])])),
      );
    });

    it("doesn't match an integer head against a float", () => {
      const spec = Type.list([
        clause(integer1, Type.list(), Type.list([atomOk])),
      ]);
      const result = match_spec_test(float1, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("matches a map head against a map with more keys", () => {
      const head = Type.map([[atomA, var1]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([var1]))]);

      const term = Type.map([
        [atomA, integer1],
        [atomB, integer2],
      ]);

      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(integer1));
    });

    it("matches an empty map head against any map", () => {
      const spec = Type.list([
        clause(Type.map(), Type.list(), Type.list([atomOk])),
      ]);

      const term = Type.map([[atomA, integer1]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomOk));
    });

    it("returns false if the term lacks a key of the map head", () => {
      const head = Type.map([[atomC, Type.atom("_")]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const term = Type.map([[atomA, integer1]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("doesn't match a float key of a map head against an integer key", () => {
      const head = Type.map([[float1, var1]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([var1]))]);
      const term = Type.map([[integer1, atomA]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("returns an error if a key of a map head is a variable", () => {
      const head = Type.map([[var1, atomA]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const term = Type.map([[integer1, atomA]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, errorResult("Variable found in map key."));
    });

    it("returns an error if a key of a map head is an underscore", () => {
      const head = Type.map([[Type.atom("_"), atomA]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const term = Type.map([[integer1, atomA]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Underscore found in map key."),
      );
    });

    it("matches a variable nested in a key of a map head as an atom", () => {
      const key = Type.tuple([atomA, var1]);
      const head = Type.map([[key, var2]]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.map([[key, integer1]]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer1])));
    });

    it("returns the error of the last container of a head first", () => {
      const head = Type.tuple([
        Type.map([[var1, integer1]]),
        Type.map([[Type.atom("_"), integer2]]),
      ]);

      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const term = Type.tuple([Type.map(), Type.map()]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult("Underscore found in map key."),
      );
    });

    it("matches a repeated variable against equal terms", () => {
      const head = Type.tuple([var1, var1]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([integer1, integer1]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer1])));
    });

    it("doesn't match a repeated variable against different terms", () => {
      const head = Type.tuple([var1, var1]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([integer1, float1]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("binds variable $0", () => {
      const var0 = Type.atom("$0");
      const spec = Type.list([clause(var0, Type.list(), Type.list([var0]))]);
      const result = match_spec_test(atomX, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomX));
    });

    it("matches a dollar atom with a leading zero as an atom", () => {
      const head = Type.atom("$01");
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const result = match_spec_test(atomX, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("binds the variable with the largest number", () => {
      const variable = Type.atom("$2147483647");
      const spec = Type.list([
        clause(variable, Type.list(), Type.list([variable])),
      ]);
      const result = match_spec_test(atomX, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomX));
    });

    it("matches a dollar atom with a number past the largest as an atom", () => {
      const head = Type.atom("$2147483648");
      const spec = Type.list([clause(head, Type.list(), Type.list([atomOk]))]);
      const result = match_spec_test(atomX, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("reads a variable number past 32 bits as its wrapped value", () => {
      const head = Type.tuple([var1, Type.atom("$4294967297")]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([atomA, atomA]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([atomA])));
    });

    it("returns the values of the variables in the order of their numbers", () => {
      const head = Type.tuple([Type.atom("$3"), var1, var2]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([integer1, atomA, Type.list([atomX])]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        okResult(Type.list([atomA, Type.list([atomX]), integer1])),
      );
    });

    it("returns the whole term for $_", () => {
      const spec = Type.list([
        clause(var1, Type.list(), Type.list([Type.atom("$_")])),
      ]);

      const term = Type.tuple([atomA, atomB]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(term));
    });

    it("returns the body result if a bound variable guard is true", () => {
      const guards = Type.list([var1]);
      const spec = Type.list([clause(var1, guards, Type.list([atomOk]))]);
      const result = match_spec_test(Type.boolean(true), spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomOk));
    });

    it("returns false if a bound variable guard is not true", () => {
      const guards = Type.list([var1]);
      const spec = Type.list([clause(var1, guards, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("returns the unbound variable errors of the guards and the body in order", () => {
      const guards = Type.list([var2, Type.atom("$3")]);
      const body = Type.list([Type.atom("$4")]);
      const spec = Type.list([clause(var1, guards, body)]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult(
          "Variable $2 is unbound.",
          "Variable $3 is unbound.",
          "Variable $4 is unbound.",
        ),
      );
    });

    it("returns an unbound variable error before the error of the list tail", () => {
      const guards = Type.improperList([var2, atomX]);
      const spec = Type.list([clause(var1, guards, Type.list([atomOk]))]);
      const result = match_spec_test(atomA, spec, atomTable);

      assertBoxedStrictEqual(
        result,
        errorResult(
          "Variable $2 is unbound.",
          "Match expression is not a proper list.",
        ),
      );
    });

    it("renumbers the variables in map keys when a head has a variable numbered 25 or more", () => {
      const var30 = Type.atom("$30");
      const head = Type.tuple([
        Type.map([[Type.tuple([atomA, var30]), integer1]]),
        var30,
      ]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);

      const term = Type.tuple([
        Type.map([[Type.tuple([atomA, Type.atom("$0")]), integer1]]),
        integer2,
      ]);

      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer2])));
    });

    it("doesn't match the variables in map keys by their old numbers after renumbering", () => {
      const var30 = Type.atom("$30");
      const key = Type.tuple([atomA, var30]);
      const head = Type.tuple([Type.map([[key, integer1]]), var30]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([Type.map([[key, integer1]]), integer2]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("renumbers the variables in map keys of clauses before the one that has a variable numbered 25 or more", () => {
      const key = Type.tuple([atomA, var1]);

      const spec = Type.list([
        clause(
          Type.tuple([Type.map([[key, integer1]])]),
          Type.list(),
          Type.list([atomOk]),
        ),
        clause(Type.tuple([Type.atom("$30")]), Type.list(), Type.list([atomX])),
      ]);

      const term = Type.tuple([Type.map([[key, integer1]])]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(atomX));
    });

    it("keeps the order of the variables after renumbering", () => {
      const head = Type.tuple([Type.atom("$30"), var1]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([integer1, integer2]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer2, integer1])));
    });

    it("returns an unbound variable error with the old number after renumbering", () => {
      const head = Type.tuple([Type.atom("$30"), var1]);
      const body = Type.list([Type.atom("$101")]);
      const spec = Type.list([clause(head, Type.list(), body)]);
      const term = Type.tuple([integer1, integer2]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, errorResult("Variable $101 is unbound."));
    });

    it("renumbers the variables that are only in map keys too", () => {
      const head = Type.tuple([
        Type.map([[Type.tuple([atomA, Type.atom("$5")]), integer1]]),
        Type.atom("$30"),
      ]);

      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);

      const term = Type.tuple([
        Type.map([[Type.tuple([atomA, Type.atom("$0")]), integer1]]),
        integer2,
      ]);

      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer2])));
    });

    it("doesn't renumber the variables when the largest in a head is $24", () => {
      const var24 = Type.atom("$24");
      const key = Type.tuple([atomA, var24]);
      const head = Type.tuple([Type.map([[key, integer1]]), var24]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);
      const term = Type.tuple([Type.map([[key, integer1]]), integer2]);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer2])));
    });

    it("renumbers the variables when a head has $25", () => {
      const var25 = Type.atom("$25");
      const head = Type.tuple([
        Type.map([[Type.tuple([atomA, var25]), integer1]]),
        var25,
      ]);
      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);

      const term = Type.tuple([
        Type.map([[Type.tuple([atomA, Type.atom("$0")]), integer1]]),
        integer2,
      ]);

      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.list([integer2])));
    });

    it("needs as many keys in the term as in a map head whose keys are the same after renumbering", () => {
      const head = Type.tuple([
        Type.map([
          [Type.tuple([atomA, var1]), var2],
          [Type.tuple([atomA, Type.atom("$4294967297")]), Type.atom("$3")],
        ]),
        Type.atom("$30"),
      ]);

      const spec = Type.list([clause(head, Type.list(), Type.list([allVars]))]);

      const term = Type.tuple([
        Type.map([[Type.tuple([atomA, Type.atom("$0")]), integer1]]),
        integer2,
      ]);

      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(Type.boolean(false)));
    });

    it("matches a deeply nested head", () => {
      const nest = (leaf) => {
        let term = leaf;

        for (let i = 0; i < Math.floor(DEEP_NESTING / 3); ++i) {
          term = Type.improperList([
            Type.map([[atomA, Type.tuple([term])]]),
            integer1,
          ]);
        }

        return term;
      };

      const spec = Type.list([
        clause(nest(var1), Type.list(), Type.list([var1])),
      ]);

      const term = nest(integer2);
      const result = match_spec_test(term, spec, atomTable);

      assertBoxedStrictEqual(result, okResult(integer2));
    });

    describe("terms in guards and bodies", () => {
      const var3 = Type.atom("$3");
      const var4 = Type.atom("$4");
      const var5 = Type.atom("$5");
      const wholeTerm = Type.atom("$_");

      const term = Type.tuple([integer1, integer2]);
      const head = Type.tuple([var1, var2]);

      // A tuple expression, {{...}}
      const tupleExpr = (...elements) => Type.tuple([Type.tuple(elements)]);

      const constExpr = (constant) =>
        Type.tuple([Type.atom("const"), constant]);

      // A map with the keys from 1 to 40, each its own value but for the key 7
      const bigMap = (value) => {
        const pairs = [];

        for (let i = 1; i <= 40; ++i) {
          pairs.push([Type.integer(i), i === 7 ? value : Type.integer(i)]);
        }

        return Type.map(pairs);
      };

      const nestTerm = (leaf, wrap, depth) => {
        let nested = leaf;

        for (let i = 0; i < depth; ++i) {
          nested = wrap(nested);
        }

        return nested;
      };

      const run = (guards, body) =>
        match_spec_test(
          term,
          Type.list([clause(head, Type.list(guards), Type.list(body))]),
          atomTable,
        );

      it("builds the terms of a body", () => {
        const rows = [
          [[tupleExpr(var1, var2)], term],
          [
            [tupleExpr(var1, tupleExpr(var2, tupleExpr(var1)))],
            Type.tuple([
              integer1,
              Type.tuple([integer2, Type.tuple([integer1])]),
            ]),
          ],
          [[tupleExpr()], Type.tuple()],
          [[Type.list([var1, var2])], Type.list([integer1, integer2])],
          [
            [Type.improperList([var1, var2])],
            Type.improperList([integer1, integer2]),
          ],
          // The tail's value is a list, so the built list is a proper one.
          [
            [Type.improperList([var1, allVars])],
            Type.list([integer1, integer1, integer2]),
          ],
          [
            [Type.list(new Array(500).fill(var1))],
            Type.list(new Array(500).fill(integer1)),
          ],
          [
            [tupleExpr(wholeTerm, allVars)],
            Type.tuple([term, Type.list([integer1, integer2])]),
          ],
          [
            [Type.list([wholeTerm, allVars])],
            Type.list([term, Type.list([integer1, integer2])]),
          ],
          [
            [tupleExpr(atomA, Type.improperList([integer1, integer2]))],
            Type.tuple([atomA, Type.improperList([integer1, integer2])]),
          ],
          [
            [Type.list([atomA, tupleExpr(atomB)])],
            Type.list([atomA, Type.tuple([atomB])]),
          ],
          [
            [tupleExpr(atomA, var1, atomB, Type.list([atomX, var2, atomY]))],
            Type.tuple([
              atomA,
              integer1,
              atomB,
              Type.list([atomX, integer2, atomY]),
            ]),
          ],
          [[var1, tupleExpr(var1), Type.list([var2])], Type.list([integer2])],
          [
            [
              Type.map([
                [atomA, var1],
                [integer3, var2],
              ]),
            ],
            Type.map([
              [atomA, integer1],
              [integer3, integer2],
            ]),
          ],
          [[Type.map([[var1, var2]])], Type.map([[integer1, integer2]])],
          [[Type.map()], Type.map()],
          [
            [Type.map([[atomA, tupleExpr(integer1)]])],
            Type.map([[atomA, Type.tuple([integer1])]]),
          ],
          [
            [tupleExpr(atomA, Type.map([[atomB, var1]]))],
            Type.tuple([atomA, Type.map([[atomB, integer1]])]),
          ],
          [
            [Type.map([[tupleExpr(var1), tupleExpr(var2)]])],
            Type.map([[Type.tuple([integer1]), Type.tuple([integer2])]]),
          ],
          [[bigMap(var2)], bigMap(integer2)],
          [
            [Type.mapPut(bigMap(var2), tupleExpr(var1), var2)],
            Type.mapPut(bigMap(integer2), Type.tuple([integer1]), integer2),
          ],
          [
            [constExpr(tupleExpr(integer3))],
            Type.tuple([Type.tuple([integer3])]),
          ],
          [[constExpr(var1)], var1],
          [[constExpr(Type.tuple([integer1]))], Type.tuple([integer1])],
          [
            [Type.list([tupleExpr(integer3), constExpr(tupleExpr(atomA))])],
            Type.list([
              Type.tuple([integer3]),
              Type.tuple([Type.tuple([atomA])]),
            ]),
          ],
          [[tupleExpr(var1, constExpr(var2))], Type.tuple([integer1, var2])],
        ];

        for (const [body, expected] of rows) {
          assertBoxedStrictEqual(run([], body), okResult(expected));
        }
      });

      it("fails the clause for a guard that builds a term other than true", () => {
        const atomTrue = Type.boolean(true);

        const guards = [
          tupleExpr(atomTrue),
          Type.list([atomTrue]),
          Type.map([[atomTrue, atomTrue]]),
          constExpr(atomX),
        ];

        for (const guard of guards) {
          assertBoxedStrictEqual(
            run([guard], [atomOk]),
            okResult(Type.boolean(false)),
          );
        }
      });

      it("passes a guard that is the constant true", () => {
        assertBoxedStrictEqual(
          run([constExpr(Type.boolean(true))], [atomOk]),
          okResult(atomOk),
        );
      });

      it("renumbers the variables in a constant when a head has $25", () => {
        const var25 = Type.atom("$25");

        const spec = Type.list([
          clause(
            Type.tuple([var25]),
            Type.list(),
            Type.list([constExpr(var25)]),
          ),
        ]);

        assertBoxedStrictEqual(
          match_spec_test(Type.tuple([integer1]), spec, atomTable),
          okResult(Type.atom("$0")),
        );
      });

      it("returns the unbound variable errors in the order the parts are compiled", () => {
        // The keys from 1 to 40 and one key that is a variable
        const bigMapWithVariableKey = Type.map([
          ...Array.from({length: 40}, (_, i) => [
            Type.integer(i + 1),
            Type.integer(i + 1),
          ]),
          [var3, var4],
        ]);

        const rows = [
          [[], [tupleExpr(var1, Type.list([var2, var3]), var4)], [4, 2, 3, 1]],
          [
            [],
            [tupleExpr(var1, Type.improperList([var2, var3, var4]), var5)],
            [5, 2, 3, 4, 1],
          ],
          [[Type.list([var2])], [tupleExpr(var3, var1)], [2, 1, 3]],
          [[], [Type.map([[var3, var4]])], [4, 3]],
          [
            [],
            [
              Type.map([
                [tupleExpr(var1), var2],
                [Type.list([var3]), var4],
              ]),
            ],
            [4, 2, 3, 1],
          ],
          [[], [bigMapWithVariableKey], [3, 4]],
        ];

        for (const [guards, body, numbers] of rows) {
          const spec = Type.list([
            clause(atomA, Type.list(guards), Type.list(body)),
          ]);

          assertBoxedStrictEqual(
            match_spec_test(atomA, spec, atomTable),
            errorResult(
              ...numbers.map((number) => `Variable $${number} is unbound.`),
            ),
          );
        }
      });

      const neitherError = (printedTerm) =>
        `${printedTerm} is neither a function call, nor a tuple (tuples are written {{ ... }}).`;

      const constError = (printedTerm) =>
        `Special form 'const' called with more than one argument in ${printedTerm}.`;

      const constName = Type.atom("const");

      // A malformed tuple, {N}
      const malformed = (number) => Type.tuple([Type.integer(number)]);

      it("returns an error for a malformed tuple or const in a guard or a body", () => {
        const rows = [
          [Type.tuple(), neitherError("{}")],
          [malformed(1), neitherError("{1}")],
          [Type.tuple([var1, atomX]), neitherError("{'$1',x}")],
          [Type.tuple([malformed(1), integer2]), neitherError("{{1},2}")],
          [Type.tuple([constName]), constError("{const}")],
          [Type.tuple([constName, atomA, atomB]), constError("{const,a,b}")],
        ];

        for (const [expression, error] of rows) {
          const expected = termErrorResult(error);

          assertBoxedStrictEqual(run([expression], [atomOk]), expected);
          assertBoxedStrictEqual(run([], [expression]), expected);
        }
      });

      it("returns the errors for malformed tuples in the order the parts are compiled", () => {
        const neitherErrors = (...numbers) =>
          numbers.map((number) => neitherError(`{${number}}`));

        const rows = [
          [
            [],
            [
              tupleExpr(
                var1,
                Type.list([malformed(1)]),
                Type.map([[var1, malformed(2)]]),
              ),
            ],
            neitherErrors(2, 1),
          ],
          [
            [],
            [
              Type.map([
                [malformed(1), malformed(2)],
                [Type.improperList([malformed(3), malformed(4)]), malformed(5)],
              ]),
            ],
            neitherErrors(5, 2, 3, 4, 1),
          ],
          [
            [malformed(1), Type.tuple([constName])],
            [malformed(2), malformed(3)],
            [
              neitherError("{1}"),
              constError("{const}"),
              ...neitherErrors(2, 3),
            ],
          ],
          [
            [],
            [tupleExpr(var3, malformed(1), var4)],
            [
              "Variable $4 is unbound.",
              neitherError("{1}"),
              "Variable $3 is unbound.",
            ],
          ],
        ];

        for (const [guards, body, errors] of rows) {
          assertBoxedStrictEqual(run(guards, body), termErrorResult(...errors));
        }
      });

      it("returns the error for a malformed tuple in an improper list of expressions", () => {
        const body = Type.improperList([malformed(1), malformed(2)]);
        const spec = Type.list([clause(atomA, Type.list(), body)]);

        assertBoxedStrictEqual(
          match_spec_test(atomA, spec, atomTable),
          termErrorResult(
            neitherError("{1}"),
            "Match expression is not a proper list.",
          ),
        );
      });

      it("doesn't compile the clauses after one with a malformed tuple", () => {
        const spec = Type.list([
          clause(atomB, Type.list(), Type.list([malformed(1)])),
          clause(atomA, Type.list(), Type.list([malformed(2)])),
        ]);

        assertBoxedStrictEqual(
          match_spec_test(atomA, spec, atomTable),
          termErrorResult(neitherError("{1}")),
        );
      });

      it("renumbers the variables in a printed term when a head has $25", () => {
        const var25 = Type.atom("$25");
        const var26 = Type.atom("$26");

        const body = Type.list([
          Type.tuple([constName, var25, atomX]),
          var26,
          Type.tuple([var26, integer1]),
        ]);

        const spec = Type.list([
          clause(Type.tuple([var25]), Type.list(), body),
        ]);

        assertBoxedStrictEqual(
          match_spec_test(atomA, spec, atomTable),
          termErrorResult(
            constError("{const,'$0',x}"),
            "Variable $26 is unbound.",
            neitherError("{'$1',1}"),
          ),
        );
      });

      it("doesn't count a variable that is a clause's whole guards or body when renumbering", () => {
        const var25 = Type.atom("$25");
        const head = Type.tuple([var25]);

        const expressions = Type.list([Type.tuple([constName, var25, atomX])]);
        const error = constError("{const,'$0',x}");

        const rows = [
          [
            [clause(head, expressions, var3)],
            [error, "Body clause does not return anything."],
          ],
          [
            [clause(head, var3, expressions)],
            ["Match expression is not a list.", error],
          ],
          [
            [
              clause(head, Type.list(), expressions),
              clause(atomA, Type.list(), var3),
            ],
            [error],
          ],
        ];

        for (const [clauses, errors] of rows) {
          assertBoxedStrictEqual(
            match_spec_test(atomA, Type.list(clauses), atomTable),
            termErrorResult(...errors),
          );
        }
      });

      it("cuts an error with a printed term at 99 bytes", () => {
        const wrapTuple = (nested) => Type.tuple([nested]);

        const longTuple = Type.tuple(new Array(200).fill(integer1));

        const rows = [
          [
            Type.integer(123456789012345678901234567890n),
            "{1,123456789012345678901234567890} is neither a function call, nor a tuple (tuples are written {{ .",
          ],
          [longTuple, "{1,{" + "1,".repeat(47) + "1"],
          [nestTerm(integer1, wrapTuple, 200), "{1," + "{".repeat(96)],
        ];

        for (const [printed, expected] of rows) {
          assert.equal(expected.length, 99);

          assertBoxedStrictEqual(
            run([], [Type.tuple([integer1, printed])]),
            errorResult(expected),
          );
        }

        // The last byte is the first of the two bytes of an "é".
        const atomTuple = Type.tuple([Type.atom("é".repeat(50))]);

        const bytes = [
          ...new TextEncoder().encode("{1,{" + "é".repeat(47)),
          0xc3,
        ];

        assertBoxedStrictEqual(
          run([], [Type.tuple([integer1, atomTuple])]),
          Type.tuple([
            Type.atom("error"),
            Type.list([
              Type.tuple([
                Type.atom("error"),
                Type.list(bytes.map((byte) => Type.integer(byte))),
              ]),
            ]),
          ]),
        );
      });

      it("prints integers and atoms in errors", () => {
        const rows = [
          [Type.integer(-5), "-5"],
          [
            Type.integer(123456789012345678901234567890n),
            "123456789012345678901234567890",
          ],
          [Type.atom("a_B1"), "a_B1"],
          [Type.atom("if"), "if"],
          [Type.atom("ß"), "ß"],
          [Type.atom("aéÀ"), "aéÀ"],
          [Type.atom(""), "''"],
          [Type.atom("Elixir.Enum"), "'Elixir.Enum'"],
          [Type.atom("_a"), "'_a'"],
          [Type.atom("1a"), "'1a'"],
          [Type.atom("À"), "'À'"],
          [Type.atom("÷"), "'÷'"],
          [Type.atom("a@b"), "'a@b'"],
          [Type.atom("a b"), "'a b'"],
          [Type.atom("a÷"), "'a÷'"],
          [Type.atom("a×"), "'a×'"],
          [Type.atom("aª"), "'aª'"],
          [Type.atom("ał"), "'ał'"],
          [Type.atom("a😀"), "'a😀'"],
          [Type.atom("it's\\"), "'it\\'s\\\\'"],
          [Type.atom("\n\f\t\r\b\v"), "'\\n\\f\\t\\r\\b\\v'"],
          [Type.atom("\u0000\u001f"), "'\\000\\037'"],
          [Type.atom("\u007f"), "'\u007f'"],
          [Type.atom("\u0080\u009f\u00a0"), "'\\200\\237\u00a0'"],
        ];

        for (const [printed, text] of rows) {
          assertBoxedStrictEqual(
            run([], [Type.tuple([integer1, printed])]),
            termErrorResult(neitherError(`{1,${text}}`)),
          );
        }
      });

      it("prints lists and maps in errors", () => {
        const integers = (...numbers) =>
          Type.list(numbers.map((number) => Type.integer(number)));

        const repeat = (number, count) => new Array(count).fill(number);
        const wrapList = (nested) => Type.list([nested]);
        const wrapMap = (nested) => Type.map([[integer1, nested]]);

        const rows = [
          [Type.list(), "[]"],
          [Type.map(), "#{}"],
          [Type.charlist("it's a~"), `"it's a~"`],
          [
            integers(34, 10, 9, 13, 92, 160, 255),
            [34, 92, 34, 92, 110, 9, 13, 92, 160, 255, 34],
          ],
          [integers(31), "[31]"],
          [integers(127), "[127]"],
          [integers(97, 159), "[97,159]"],
          [integers(97, 256), "[97,256]"],
          [Type.list([Type.integer(97), atomB]), "[97,b]"],
          [Type.improperList([integer1, integer2]), "[1|2]"],
          [Type.improperList([Type.integer(97), Type.integer(98)]), "[97|98]"],
          [Type.improperList([integer1, integer2, atomA]), "[1,2|a]"],
          [integers(1, 97, 98), "[1,97,98]"],
          [Type.list([atomA, Type.charlist("bc"), Type.list()]), '[a,"bc",[]]'],
          [
            Type.map([
              [atomA, integers(1)],
              [integer1, integer2],
              [Type.tuple([integer1]), Type.charlist("ab")],
            ]),
            '#{1=>2,a=>[1],{1}=>"ab"}',
          ],
          [
            Type.map([[Type.map(), Type.map([[Type.list(), Type.tuple()]])]]),
            "#{#{}=>#{[]=>{}}}",
          ],
          // Cut at 99 bytes. The whole list is checked for being a string, also past the cut.
          [integers(...repeat(97, 200)), '"' + "a".repeat(200)],
          [integers(...repeat(255, 200)), [34, ...repeat(255, 200)]],
          [integers(...repeat(97, 94), 34, 97), '"' + "a".repeat(94) + '\\"a'],
          [integers(...repeat(97, 200), 1, 1), "[" + "97,".repeat(200)],
          [
            Type.improperList([...repeat(97, 200), atomB]),
            "[" + "97,".repeat(200),
          ],
          [integers(...repeat(1, 200)), "[" + "1,".repeat(200)],
          [nestTerm(integer1, wrapList, 200), "[".repeat(200)],
          [nestTerm(integer1, wrapMap, 200), "#{1=>".repeat(200)],
        ];

        const encode = (text) => Array.from(new TextEncoder().encode(text));

        for (const [printed, text] of rows) {
          const printedBytes = typeof text === "string" ? encode(text) : text;
          const [prefix, suffix] = neitherError("{1,|}").split("|");

          assertBoxedStrictEqual(
            run([], [Type.tuple([integer1, printed])]),
            termErrorResult([
              ...encode(prefix),
              ...printedBytes,
              ...encode(suffix),
            ]),
          );
        }
      });

      it("renumbers the variables in a printed map when a head has $25", () => {
        const [var25, var26, var30, var4294967297] = [
          "$25",
          "$26",
          "$30",
          "$4294967297",
        ].map((name) => Type.atom(name));

        const rows = [
          [[[var25, var30]], "#{'$0'=>'$2'}"],
          // The keys keep the order they had before.
          [
            [
              [Type.tuple([var25]), integer1],
              [Type.tuple([var3]), integer2],
            ],
            "#{{'$1'}=>1,{'$0'}=>2}",
          ],
          // Both keys are variable 1, whose number wraps in the second one.
          [
            [
              [Type.tuple([var1]), integer1],
              [Type.tuple([var4294967297]), integer2],
            ],
            "#{{'$0'}=>1,{'$0'}=>2}",
          ],
        ];

        for (const [entries, text] of rows) {
          const printed = Type.tuple([integer1, Type.map(entries)]);
          const body = Type.list([var26, printed]);

          const spec = Type.list([
            clause(Type.tuple([var25]), Type.list(), body),
          ]);

          assertBoxedStrictEqual(
            match_spec_test(atomA, spec, atomTable),
            termErrorResult(
              "Variable $26 is unbound.",
              neitherError(`{1,${text}}`),
            ),
          );
        }
      });

      it("builds nested tuples and lists", () => {
        const wrapList = (nested) => Type.list([nested]);
        const wrapTuple = (nested) => Type.tuple([nested]);
        const depth = 500;

        const rows = [
          [nestTerm(var1, tupleExpr, depth), wrapTuple],
          [nestTerm(var1, wrapList, depth), wrapList],
        ];

        for (const [body, wrap] of rows) {
          assertBoxedStrictEqual(
            run([], [body]),
            okResult(nestTerm(integer1, wrap, depth)),
          );
        }
      });

      // The server refuses bodies this deep, so these can't be mirrored by the consistency tests.
      it("builds terms of any depth without overflowing the stack", () => {
        const wrapTuple = (nested) => Type.tuple([nested]);
        const depth = 100_000;

        const rows = [
          [
            nestTerm(var1, tupleExpr, depth),
            nestTerm(integer1, wrapTuple, depth),
          ],
          [
            Type.list(new Array(depth).fill(var1)),
            Type.list(new Array(depth).fill(integer1)),
          ],
        ];

        for (const [body, expected] of rows) {
          assert.isTrue(
            Interpreter.isStrictlyEqual(run([], [body]), okResult(expected)),
          );
        }
      });
    });

    it("raises ArgumentError if the third argument is not a valid type", () => {
      const spec = Type.list([clause(atomA, Type.list(), Type.list([atomOk]))]);

      assertBoxedError(
        () => match_spec_test(atomA, spec, atomX),
        "ArgumentError",
        buildArgumentErrorMsg(3, "invalid type for match spec"),
      );
    });

    it("raises ArgumentError if the type is trace and the term is not a list", () => {
      const spec = Type.list([clause(atomA, Type.list(), Type.list([atomOk]))]);

      assertBoxedError(
        () => match_spec_test(atomA, spec, Type.atom("trace")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    // The server answers these, so they can't be mirrored by the consistency tests. A bare tuple
    // like {is_atom, a} is a function call.
    describe("what Hologram doesn't implement yet", () => {
      it("throws for the trace dialect", () => {
        const spec = Type.list([
          clause(Type.list(), Type.list(), Type.list([atomOk])),
        ]);

        assert.throw(
          () => match_spec_test(Type.list(), spec, Type.atom("trace")),
          HologramInterpreterError,
          "erlang:match_spec_test/3 with the trace dialect is not yet implemented in Hologram",
        );
      });

      const call = Type.tuple([Type.atom("is_atom"), atomA]);

      const callsMessage =
        "function calls in match specification guards and bodies are not yet implemented in Hologram";

      const assertThrows = (guards, body, message) => {
        const spec = Type.list([clause(atomA, guards, body)]);

        assert.throw(
          () => match_spec_test(atomA, spec, atomTable),
          HologramInterpreterError,
          message,
        );
      };

      it("throws for a function call in a body", () => {
        const malformedTuple = Type.tuple([integer1]);

        const expressions = [
          call,
          Type.list([atomA, call]),
          Type.improperList([atomA, call]),
          // The malformed tuple is compiled first, and its error doesn't end the clause.
          Type.tuple([Type.tuple([call, malformedTuple])]),
          Type.map([[atomA, call]]),
        ];

        for (const expression of expressions) {
          assertThrows(Type.list(), Type.list([expression]), callsMessage);
        }
      });

      it("throws for a clause that has both an error and a function call", () => {
        assertThrows(Type.list([call]), atomX, callsMessage);
      });

      it("returns the error of a clause before the clause with a function call", () => {
        const body = Type.list([call]);

        const spec = Type.list([
          clause(atomA, Type.list(), Type.list()),
          clause(atomB, Type.list(), body),
        ]);

        const result = match_spec_test(atomA, spec, atomTable);

        assertBoxedStrictEqual(
          result,
          errorResult("Body clause does not return anything."),
        );
      });
    });
  });

  describe("max/2", () => {
    const testedFun = Erlang["max/2"];

    it("returns the first term when it is larger", () => {
      assert.equal(testedFun(integer2, integer1), integer2);
    });

    it("returns the second term when it is larger", () => {
      assert.equal(testedFun(integer1, integer2), integer2);
    });

    it("returns the first term when the terms are equal", () => {
      assert.equal(testedFun(integer1, float1), integer1);
    });

    it("returns the larger term of different types", () => {
      assert.equal(testedFun(atomA, integer1), atomA);
    });

    it("returns the larger map", () => {
      assert.equal(testedFun(mapA1, mapB1), mapB1);
    });

    it("returns the first map when the maps are equal", () => {
      assert.equal(testedFun(mapA1, mapA1Float), mapA1);
    });
  });

  describe("md5/1", () => {
    const md5 = Erlang["md5/1"];

    it("hashes the RFC 1321 test vectors", () => {
      const vectors = [
        ["", "d41d8cd98f00b204e9800998ecf8427e"],
        ["a", "0cc175b9c0f1b6a831c399e269772661"],
        ["abc", "900150983cd24fb0d6963f7d28e17f72"],
        ["message digest", "f96b697d7cb7938d525a2f31aaf161d0"],
        ["abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"],
        [
          "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789",
          "d174ab98d277d9f5a5611c2c9f419d9f",
        ],
        [
          "12345678901234567890123456789012345678901234567890123456789012345678901234567890",
          "57edf4a22be3c955ac49da2e2107b67a",
        ],
      ];

      for (const [data, digest] of vectors) {
        assertBoxedStrictEqual(
          md5(Type.bitstring(data)),
          Bitstring.fromHex(digest),
        );
      }
    });

    it("hashes data with a length around the padding and block edges", () => {
      const digests = [
        [55, "ef1772b6dff9a122358552954ad0df65"],
        [56, "3b0c8ac703f828b04c6c197006d17218"],
        [57, "652b906d60af96844ebd21b674f35e93"],
        [63, "b06521f39153d618550606be297466d5"],
        [64, "014842d480b571495a4a0363793f7367"],
        [65, "c743a45e0d2e6a95cb859adae0248435"],
        [119, "8a7bd0732ed6a28ce75f6dabc90e1613"],
        [120, "5f61c0ccad4cac44c75ff505e1f1e537"],
        [128, "e510683b3f5ffe4093d021808bc6ff70"],
      ];

      for (const [length, digest] of digests) {
        assertBoxedStrictEqual(
          md5(Type.bitstring("a".repeat(length))),
          Bitstring.fromHex(digest),
        );
      }
    });

    it("hashes bytes that are not valid UTF-8", () => {
      assertBoxedStrictEqual(
        md5(Bitstring.fromBytes([255, 0, 128, 254])),
        Bitstring.fromHex("9fbe01ce18f44006eab926b7c4cda950"),
      );
    });

    it("hashes an iolist like the binary it makes", () => {
      const iolist = Type.improperList([
        Type.bitstring("he"),
        Type.list([Type.integer(108), Type.list([Type.bitstring("lo")])]),
        Type.integer(32),
        Type.bitstring("world"),
      ]);

      assertBoxedStrictEqual(
        md5(iolist),
        Bitstring.fromHex("5eb63bbbe01eeed093cb22bb8f5acdc3"),
      );
    });

    it("hashes a binary that starts inside a byte of a bigger bitstring", () => {
      // "hello world" between two 4-bit integers
      const bitstring = Bitstring.fromHex("568656c6c6f20776f726c645");
      const data = Bitstring.takeChunk(bitstring, 4, 88);

      assertBoxedStrictEqual(
        md5(data),
        Bitstring.fromHex("5eb63bbbe01eeed093cb22bb8f5acdc3"),
      );
    });

    it("hashes a large binary", () => {
      const bytes = Uint8Array.from({length: 100_000}, (_byte, i) => i % 251);

      assertBoxedStrictEqual(
        md5(Bitstring.fromBytes(bytes)),
        Bitstring.fromHex("28cb595c158e9b74e34ae9e8da710fff"),
      );
    });

    it("raises ArgumentError if the argument is an atom", () => {
      assertBoxedError(
        () => md5(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError if the argument is a bitstring that is not a binary", () => {
      assertBoxedError(
        () => md5(Type.bitstring([1, 0, 1])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError if the list has a byte out of range", () => {
      assertBoxedError(
        () => md5(Type.list([Type.integer(256)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("raises ArgumentError if the improper tail of the list is an integer", () => {
      const iolist = Type.improperList([Type.bitstring("a"), Type.integer(1)]);

      assertBoxedError(
        () => md5(iolist),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an iodata term"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        md5(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("md5", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("md5_final/1", () => {
    const md5_final = Erlang["md5_final/1"];
    const md5_init = Erlang["md5_init/0"];
    const md5_update = Erlang["md5_update/2"];

    it("gives the digest of empty data for a fresh context", () => {
      assertBoxedStrictEqual(
        md5_final(md5_init()),
        Bitstring.fromHex("d41d8cd98f00b204e9800998ecf8427e"),
      );
    });

    it("gives the same digest when called twice", () => {
      const context = md5_update(md5_init(), Type.bitstring("abc"));
      const digest = Bitstring.fromHex("900150983cd24fb0d6963f7d28e17f72");

      assertBoxedStrictEqual(md5_final(context), digest);
      assertBoxedStrictEqual(md5_final(context), digest);
    });

    it("leaves the context usable for another update", () => {
      const context = md5_update(md5_init(), Type.bitstring("hello "));
      md5_final(context);

      assertBoxedStrictEqual(
        md5_final(md5_update(context, Type.bitstring("world"))),
        Bitstring.fromHex("5eb63bbbe01eeed093cb22bb8f5acdc3"),
      );
    });

    it("finishes a context with a full buffer", () => {
      const context = md5_update(
        md5_update(md5_init(), Type.bitstring("a".repeat(60))),
        Type.bitstring("bbbb"),
      );

      assertBoxedStrictEqual(
        md5_final(context),
        Bitstring.fromHex("be178d750c9dc9ab2b8b304a41ce263e"),
      );
    });

    it("wraps the byte count at 2^64", () => {
      // 2^64 - 64 hashed bytes and 64 pending ones
      const context = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "c0ffffffffffffff" +
          "4000000000000000" +
          "61".repeat(64),
      );

      assertBoxedStrictEqual(
        md5_final(context),
        Bitstring.fromHex("9c06142d8ff072ddb52ff1e2e4029467"),
      );
    });

    // JS only: no MD5 function makes such a context, and the BEAM reads out of bounds on it.
    it("raises ArgumentError if the pending byte count is above 64", () => {
      const context = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "0000000000000000" +
          "4100000000000000" +
          "00".repeat(64),
      );

      assertBoxedError(
        () => md5_final(context),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the context is not a binary", () => {
      assertBoxedError(
        () => md5_final(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the context has a wrong size", () => {
      assertBoxedError(
        () => md5_final(Type.bitstring("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid MD5 context"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        md5_final(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("md5_final", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("md5_init/0", () => {
    it("returns the initial context", () => {
      const expected = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" + "00".repeat(80),
      );

      assert.deepStrictEqual(Erlang["md5_init/0"](), expected);
    });
  });

  describe("md5_update/2", () => {
    const md5_final = Erlang["md5_final/1"];
    const md5_init = Erlang["md5_init/0"];
    const md5_update = Erlang["md5_update/2"];

    it("gives the digest of the whole data wherever it is split", () => {
      const data = Bitstring.fromBytes(
        Uint8Array.from({length: 130}, (_byte, i) => i),
      );

      const digest = Bitstring.fromHex("7c05c285d0263c40a0437421b387a2a1");

      for (let size = 0; size <= 130; size++) {
        const part1 = Bitstring.takeChunk(data, 0, 8 * size);
        const part2 = Bitstring.takeChunk(data, 8 * size, 8 * (130 - size));
        const context = md5_update(md5_update(md5_init(), part1), part2);

        assertBoxedStrictEqual(md5_final(context), digest);
      }
    });

    it("returns an equal context for empty data", () => {
      const context = md5_update(md5_init(), Type.bitstring("abc"));

      assertBoxedStrictEqual(md5_update(context, Type.bitstring("")), context);
    });

    it("hashes an iolist like the binary it makes", () => {
      const iolist = Type.improperList([
        Type.bitstring("he"),
        Type.list([Type.integer(108), Type.list([Type.bitstring("lo")])]),
        Type.integer(32),
        Type.bitstring("world"),
      ]);

      assertBoxedStrictEqual(
        md5_final(md5_update(md5_init(), iolist)),
        Bitstring.fromHex("5eb63bbbe01eeed093cb22bb8f5acdc3"),
      );
    });

    it("doesn't change the given context", () => {
      const context = md5_update(md5_init(), Type.bitstring("abc"));
      md5_update(context, Type.bitstring("a".repeat(100)));

      assertBoxedStrictEqual(
        md5_final(context),
        Bitstring.fromHex("900150983cd24fb0d6963f7d28e17f72"),
      );
    });

    it("continues from a context with a full buffer", () => {
      const context = md5_update(
        md5_update(md5_init(), Type.bitstring("a".repeat(60))),
        Type.bitstring("bbbb"),
      );

      assertBoxedStrictEqual(md5_update(context, Type.bitstring("")), context);

      assertBoxedStrictEqual(
        md5_final(md5_update(context, Type.bitstring("c"))),
        Bitstring.fromHex("296e768251a6a590e0a3bae7bfee85f0"),
      );
    });

    it("context after 3 bytes", () => {
      const context = md5_update(md5_init(), Type.bitstring("abc"));

      const expected = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "0000000000000000" +
          "0300000000000000" +
          "616263" +
          "00".repeat(61),
      );

      assertBoxedStrictEqual(context, expected);
    });

    it("context after 64 bytes", () => {
      const context = md5_update(md5_init(), Type.bitstring("a".repeat(64)));

      const expected = Bitstring.fromHex(
        "56ffd48962d95c1233deca6925e33300" +
          "4000000000000000" +
          "0000000000000000" +
          "00".repeat(64),
      );

      assertBoxedStrictEqual(context, expected);
    });

    it("context after 65 bytes", () => {
      const context = md5_update(md5_init(), Type.bitstring("a".repeat(65)));

      const expected = Bitstring.fromHex(
        "56ffd48962d95c1233deca6925e33300" +
          "4000000000000000" +
          "0100000000000000" +
          "61" +
          "00".repeat(63),
      );

      assertBoxedStrictEqual(context, expected);
    });

    it("context after 60 and 4 bytes", () => {
      const context = md5_update(
        md5_update(md5_init(), Type.bitstring("a".repeat(60))),
        Type.bitstring("b".repeat(4)),
      );

      const expected = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "0000000000000000" +
          "4000000000000000" +
          "61".repeat(60) +
          "62".repeat(4),
      );

      assertBoxedStrictEqual(context, expected);
    });

    it("context after 60 and 5 bytes", () => {
      const context = md5_update(
        md5_update(md5_init(), Type.bitstring("a".repeat(60))),
        Type.bitstring("b".repeat(5)),
      );

      const expected = Bitstring.fromHex(
        "dda901dc94839f3f051e1a97fd115e3c" +
          "4000000000000000" +
          "0100000000000000" +
          "62" +
          "61".repeat(59) +
          "62".repeat(4),
      );

      assertBoxedStrictEqual(context, expected);
    });

    it("wraps the byte count at 2^64", () => {
      // 2^64 - 64 hashed bytes and 60 pending ones
      const fullContext = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "c0ffffffffffffff" +
          "3c00000000000000" +
          "61".repeat(64),
      );

      const context = md5_update(fullContext, Type.bitstring("a".repeat(10)));

      const expected = Bitstring.fromHex(
        "56ffd48962d95c1233deca6925e33300" +
          "0000000000000000" +
          "0600000000000000" +
          "61".repeat(64),
      );

      assertBoxedStrictEqual(context, expected);
    });

    // JS only: no MD5 function makes such a context, and the BEAM writes out of bounds on it.
    it("raises ArgumentError if the pending byte count is above 64", () => {
      const context = Bitstring.fromHex(
        "0123456789abcdeffedcba9876543210" +
          "0000000000000000" +
          "4100000000000000" +
          "00".repeat(64),
      );

      assertBoxedError(
        () => md5_update(context, Type.bitstring("abc")),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the context is not a binary", () => {
      assertBoxedError(
        () => md5_update(Type.atom("abc"), Type.bitstring("data")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the context has a wrong size", () => {
      assertBoxedError(
        () => md5_update(Type.bitstring("abc"), Type.bitstring("data")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid MD5 context"),
      );
    });

    it("raises ArgumentError if the data is not iodata", () => {
      assertBoxedError(
        () => md5_update(md5_init(), Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an iodata term"),
      );
    });

    it("raises ArgumentError if both the context and the data are invalid", () => {
      assertBoxedError(
        () => md5_update(Type.bitstring("abc"), Type.atom("abc")),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "invalid MD5 context"],
          [2, "not an iodata term"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        md5_update(Type.atom("a"), Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "md5_update",
          Type.list([Type.atom("a"), Type.atom("abc")]),
        ),
      ]);
    });
  });

  describe("min/2", () => {
    const testedFun = Erlang["min/2"];

    it("returns the first term when it is smaller", () => {
      assert.equal(testedFun(integer1, integer2), integer1);
    });

    it("returns the second term when it is smaller", () => {
      assert.equal(testedFun(integer2, integer1), integer1);
    });

    it("returns the first term when the terms are equal", () => {
      assert.equal(testedFun(integer1, float1), integer1);
    });

    it("returns the smaller term of different types", () => {
      assert.equal(testedFun(atomA, integer1), integer1);
    });

    it("returns the smaller map", () => {
      assert.equal(testedFun(mapB1, mapA1), mapA1);
    });

    it("returns the first map when the maps are equal", () => {
      assert.equal(testedFun(mapA1, mapA1Float), mapA1);
    });
  });

  describe("monitor/2", () => {
    const monitor = Erlang["monitor/2"];
    const clientNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);
    const clockService = Type.atom("clock_service");
    const name = Type.atom("my_name");
    const noproc = Type.atom("noproc");
    const port = Type.atom("port");
    const processAtom = Type.atom("process");
    const reason = Type.atom("my_reason");
    const remotePid = Type.pid("a@host", [5, 0, 7]);
    const timeOffset = Type.atom("time_offset");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    function spawnWaiting() {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      return process;
    }

    function deadPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      return process.pid;
    }

    const downMessage = (ref, type, item, reason) =>
      Type.tuple([Type.atom("DOWN"), ref, type, item, reason]);

    const mailbox = () => Scheduler.current().mailbox;

    it("monitors a live process, which sends DOWN with its exit reason when it ends", () => {
      const process = spawnWaiting();

      const ref = monitor(processAtom, process.pid);

      assert.isTrue(Type.isReference(ref));
      assert.deepStrictEqual(mailbox(), []);
      assert.strictEqual(process.monitoredBy.size, 1);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref, processAtom, process.pid, reason),
      ]);

      assert.strictEqual(Scheduler.current().monitors.size, 0);
    });

    it("gives a new reference each time, and each monitor fires", () => {
      const process = spawnWaiting();

      const ref1 = monitor(processAtom, process.pid);
      const ref2 = monitor(processAtom, process.pid);

      assert.notDeepEqual(ref1, ref2);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref1, processAtom, process.pid, reason),
        downMessage(ref2, processAtom, process.pid, reason),
      ]);
    });

    it("makes no monitor of the caller on itself", () => {
      const ref = monitor(processAtom, ERTS.INIT_PID);

      assert.isTrue(Type.isReference(ref));
      assert.isNull(Scheduler.current().monitors);
      assert.isNull(Scheduler.current().monitoredBy);
      assert.deepStrictEqual(mailbox(), []);
    });

    it("sends DOWN with noproc at once for a process that has ended, or a PID of the client's node from another creation", () => {
      for (const pid of [
        deadPid(),
        Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]),
      ]) {
        const ref = monitor(processAtom, pid);

        assert.deepStrictEqual(
          mailbox().at(-1),
          downMessage(ref, processAtom, pid, noproc),
        );
      }

      assert.isNull(Scheduler.current().monitors);
    });

    it("sends DOWN with noconnection at once for a process of another node", () => {
      const ref = monitor(processAtom, remotePid);

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref, processAtom, remotePid, Type.atom("noconnection")),
      ]);
    });

    it("monitors a process by its name, also given with the client's node", () => {
      const process = spawnWaiting();
      const namedItem = Type.tuple([name, clientNode]);
      Scheduler.register(name, process);

      const ref1 = monitor(processAtom, name);
      const ref2 = monitor(processAtom, namedItem);

      assert.deepStrictEqual(mailbox(), []);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref1, processAtom, namedItem, reason),
        downMessage(ref2, processAtom, namedItem, reason),
      ]);
    });

    it("keeps watching the process when its name is unregistered", () => {
      const process = spawnWaiting();
      Scheduler.register(name, process);

      const ref = monitor(processAtom, name);
      Scheduler.unregister(name);

      assert.deepStrictEqual(mailbox(), []);

      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref, processAtom, Type.tuple([name, clientNode]), reason),
      ]);
    });

    it("makes no monitor of the caller on itself by its name", () => {
      Scheduler.register(name, Scheduler.current());

      const ref = monitor(processAtom, name);

      assert.isTrue(Type.isReference(ref));
      assert.isNull(Scheduler.current().monitors);
      assert.isNull(Scheduler.current().monitoredBy);
      assert.deepStrictEqual(mailbox(), []);
    });

    it("sends DOWN with noproc at once for a port monitor on the name of a process", () => {
      Scheduler.register(name, Scheduler.current());

      const ref = monitor(port, name);

      assert.deepStrictEqual(mailbox(), [
        downMessage(ref, port, Type.tuple([name, clientNode]), noproc),
      ]);
    });

    it("sends DOWN with noproc at once for a name nobody has, also given with the client's node", () => {
      for (const type of [processAtom, port]) {
        for (const item of [name, Type.tuple([name, clientNode])]) {
          const ref = monitor(type, item);

          assert.deepStrictEqual(
            mailbox().at(-1),
            downMessage(ref, type, Type.tuple([name, clientNode]), noproc),
          );
        }
      }

      assert.strictEqual(mailbox().length, 4);
    });

    it("sends DOWN with noproc at once for a port, also of the client's node from another creation", () => {
      for (const item of [closedPort, otherCreationPort]) {
        const ref = monitor(port, item);

        assert.deepStrictEqual(
          mailbox().at(-1),
          downMessage(ref, port, item, noproc),
        );
      }
    });

    it("monitors the time offset with a monitor that never fires", () => {
      const ref = monitor(timeOffset, clockService);

      assert.isTrue(Type.isReference(ref));
      assert.deepStrictEqual(mailbox(), []);

      const entry = Scheduler.current().monitors.get(Type.encodeMapKey(ref));

      assert.isNull(entry.target);
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(entry.type, timeOffset);
      assert.deepStrictEqual(entry.item, clockService);
    });

    it("monitors from a spawned process", () => {
      const target = spawnWaiting();
      let ref = null;

      const owner = Scheduler.spawn(() => {
        ref = monitor(processAtom, target.pid);
        return Scheduler.pause(() => null);
      }, []);

      Scheduler.run();
      Scheduler.exitSignal(ERTS.INIT_PID, target, reason, "exit");

      assert.deepStrictEqual(owner.mailbox, [
        downMessage(ref, processAtom, target.pid, reason),
      ]);
    });

    it("raises ArgumentError if the type is not a monitor type", () => {
      for (const type of [atomA, Type.integer(1)]) {
        assertBoxedError(
          () => monitor(type, ERTS.INIT_PID),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid monitor type"),
        );
      }
    });

    it("raises ArgumentError if a process item is not a pid, a name or a name on the client's node", () => {
      for (const item of [
        Type.integer(1),
        closedPort,
        Type.reference(
          ERTS.nodeTable.CLIENT_NODE,
          ERTS.nodeTable.clientCreation,
          [3, 2, 1],
        ),
        Type.tuple([name, Type.atom("a@host")]),
        Type.tuple([Type.integer(1), clientNode]),
        Type.tuple([name, clientNode, clientNode]),
      ]) {
        assertBoxedError(
          () => monitor(processAtom, item),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a pid"),
        );
      }
    });

    it("raises ArgumentError if a port item is not a port, a name or a name on the client's node", () => {
      for (const item of [
        Type.integer(1),
        ERTS.INIT_PID,
        Type.tuple([name, Type.atom("a@host")]),
      ]) {
        assertBoxedError(
          () => monitor(port, item),
          "ArgumentError",
          buildArgumentErrorMsg(2, "not a port"),
        );
      }
    });

    it("raises ArgumentError if a port item is a port of another node", () => {
      assertBoxedError(
        () => monitor(port, remotePort),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a local port"),
      );
    });

    it("raises ArgumentError if a time offset item is not clock_service", () => {
      for (const item of [atomA, ERTS.INIT_PID]) {
        assertBoxedError(
          () => monitor(timeOffset, item),
          "ArgumentError",
          "argument error",
        );
      }
    });

    it("error frame carries args and error_info", () => {
      const args = [processAtom, Type.integer(1)];

      assert.deepStrictEqual(catchError(() => monitor(...args)).stacktrace, [
        ertsErrorFrame("monitor", Type.list(args)),
      ]);
    });

    it("error frame carries the badtype cause for a bad type", () => {
      const args = [atomA, ERTS.INIT_PID];

      assert.deepStrictEqual(catchError(() => monitor(...args)).stacktrace, [
        ertsErrorFrame("monitor", Type.list(args), "badtype"),
      ]);
    });

    // Client-only
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace("monitor", [atomA, atomB], "_monitor", 3);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const type of [processAtom, atomA]) {
        assert.throw(
          () => monitor(type, ERTS.INIT_PID),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("monitor/3", () => {
    const demonitor = Erlang["demonitor/2"];
    const monitor = Erlang["monitor/3"];
    const send = Erlang["send/2"];
    const unalias = Erlang["unalias/1"];

    const clientNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);
    const clockService = Type.atom("clock_service");
    const info = Type.list([Type.atom("info")]);
    const name = Type.atom("my_name");
    const noproc = Type.atom("noproc");
    const port = Type.atom("port");
    const processAtom = Type.atom("process");
    const reason = Type.atom("my_reason");
    const remotePid = Type.pid("a@host", [5, 0, 7]);
    const tag = Type.tuple([Type.atom("my_tag"), integer1]);
    const timeOffset = Type.atom("time_offset");

    const modes = ["explicit_unalias", "demonitor", "reply_demonitor"];
    const aliasOption = (mode) =>
      Type.tuple([Type.atom("alias"), Type.atom(mode)]);
    const tagOption = (term) => Type.tuple([Type.atom("tag"), term]);

    const mailbox = () => Scheduler.current().mailbox;

    function spawnWaiting() {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      return process;
    }

    const end = (process) =>
      Scheduler.exitSignal(ERTS.INIT_PID, process, reason, "exit");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("with no options is like monitor/2", () => {
      const process = spawnWaiting();

      const ref = monitor(processAtom, process.pid, Type.list());
      send(ref, integer1);
      end(process);

      assert.deepStrictEqual(mailbox(), [
        Type.tuple([Type.atom("DOWN"), ref, processAtom, process.pid, reason]),
      ]);
    });

    it("the tag takes the place of DOWN when the process ends", () => {
      const process = spawnWaiting();

      const ref = monitor(
        processAtom,
        process.pid,
        Type.list([tagOption(tag)]),
      );
      end(process);

      assert.deepStrictEqual(mailbox(), [
        Type.tuple([tag, ref, processAtom, process.pid, reason]),
      ]);
    });

    it("the tag takes the place of DOWN in the messages sent at once", () => {
      const deadPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [5, 0, 7]);
      const namedItem = Type.tuple([name, clientNode]);

      for (const [type, item, downItem, downReason] of [
        [processAtom, deadPid, deadPid, noproc],
        [processAtom, name, namedItem, noproc],
        [processAtom, remotePid, remotePid, Type.atom("noconnection")],
        [port, closedPort, closedPort, noproc],
      ]) {
        const ref = monitor(type, item, Type.list([tagOption(tag)]));

        assert.deepStrictEqual(
          mailbox().at(-1),
          Type.tuple([tag, ref, type, downItem, downReason]),
        );
      }
    });

    it("takes the options for a monitor of a live process by its name", () => {
      const process = spawnWaiting();
      Scheduler.register(name, process);

      const ref = monitor(
        processAtom,
        name,
        Type.list([aliasOption("demonitor"), tagOption(tag)]),
      );

      send(ref, integer1);
      end(process);

      assert.deepStrictEqual(mailbox(), [
        integer1,
        Type.tuple([
          tag,
          ref,
          processAtom,
          Type.tuple([name, clientNode]),
          reason,
        ]),
      ]);

      assertBoxedFalse(unalias(ref));
    });

    it("each alias mode takes messages until its monitor is taken away", () => {
      for (const [mode, received, isActive, receivedAfterwards] of [
        ["explicit_unalias", 2, true, 1],
        ["demonitor", 2, true, 0],
        ["reply_demonitor", 1, false, 0],
      ]) {
        const options = Type.list([aliasOption(mode)]);
        const ref = monitor(processAtom, spawnWaiting().pid, options);
        const count = mailbox().length;

        send(ref, integer1);
        send(ref, integer2);

        assert.strictEqual(mailbox().length - count, received);
        assert.deepStrictEqual(demonitor(ref, info), Type.boolean(isActive));

        send(ref, integer3);

        assert.strictEqual(
          mailbox().length - count,
          received + receivedAfterwards,
        );
      }
    });

    it("only an explicit_unalias alias stays after the DOWN, also after one sent at once", () => {
      for (const mode of modes) {
        const options = Type.list([aliasOption(mode)]);
        const process = spawnWaiting();
        const ref = monitor(processAtom, process.pid, options);
        end(process);

        for (const goneRef of [
          ref,
          monitor(processAtom, process.pid, options),
          monitor(processAtom, name, options),
          monitor(processAtom, remotePid, options),
          monitor(port, closedPort, options),
        ]) {
          const count = mailbox().length;
          const isKept = mode === "explicit_unalias";

          send(goneRef, integer1);

          assert.strictEqual(mailbox().length - count, isKept ? 1 : 0);
          assert.deepStrictEqual(unalias(goneRef), Type.boolean(isKept));
        }
      }
    });

    it("makes no alias for a monitor of the caller on itself", () => {
      Scheduler.register(name, Scheduler.current());

      for (const mode of modes) {
        for (const item of [ERTS.INIT_PID, name]) {
          const ref = monitor(
            processAtom,
            item,
            Type.list([aliasOption(mode)]),
          );

          send(ref, integer1);

          assertBoxedFalse(unalias(ref));
        }
      }

      assert.deepStrictEqual(mailbox(), []);
    });

    it("makes an alias for a monitor of the time offset", () => {
      for (const mode of modes) {
        const count = mailbox().length;

        const ref = monitor(
          timeOffset,
          clockService,
          Type.list([aliasOption(mode)]),
        );

        send(ref, integer1);
        send(ref, integer2);

        const isReply = mode === "reply_demonitor";
        assert.strictEqual(mailbox().length - count, isReply ? 1 : 2);
        assert.deepStrictEqual(demonitor(ref, info), Type.boolean(!isReply));
      }
    });

    it("the last one of repeated options wins", () => {
      const process = spawnWaiting();

      const ref = monitor(
        processAtom,
        process.pid,
        Type.list([
          tagOption(atomA),
          aliasOption("reply_demonitor"),
          tagOption(atomB),
          aliasOption("explicit_unalias"),
        ]),
      );

      end(process);

      assert.deepStrictEqual(mailbox(), [
        Type.tuple([atomB, ref, processAtom, process.pid, reason]),
      ]);

      assertBoxedTrue(unalias(ref));
    });

    // Client-only
    it("keeps whether priority was given, on the monitor and not on its alias", () => {
      const {pid} = spawnWaiting();
      const alias = aliasOption("demonitor");

      for (const [options, priority] of [
        [Type.list([alias]), false],
        [Type.list([Type.atom("priority"), alias]), true],
      ]) {
        const ref = monitor(processAtom, pid, options);
        const entry = Scheduler.current().monitors.get(Type.encodeMapKey(ref));

        assert.strictEqual(entry.priority, priority);
        assert.isFalse(Scheduler.lookupAlias(ref).priority);
      }
    });

    it("raises ArgumentError if an option is invalid", () => {
      for (const option of [
        atomA,
        Type.atom("alias"),
        Type.atom("tag"),
        aliasOption("reply"),
        Type.tuple([Type.atom("alias"), integer1]),
        Type.tuple([Type.atom("tag"), atomA, atomB]),
        Type.tuple([Type.atom("priority"), Type.boolean(true)]),
        Type.tuple([integer1, atomA]),
        integer1,
      ]) {
        assertBoxedError(
          () =>
            monitor(
              processAtom,
              ERTS.INIT_PID,
              Type.list([Type.atom("priority"), option]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid option in list"),
        );
      }
    });

    it("raises ArgumentError if the options are not a proper list", () => {
      for (const [options, message] of [
        [atomA, "not a list"],
        [
          Type.improperList([Type.atom("priority"), atomA]),
          "not a proper list",
        ],
      ]) {
        assertBoxedError(
          () => monitor(processAtom, ERTS.INIT_PID, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, message),
        );
      }
    });

    it("checks the options before the type and the item", () => {
      const options = Type.list([atomA]);

      for (const args of [
        [atomA, ERTS.INIT_PID, options],
        [processAtom, integer1, options],
        [timeOffset, atomA, options],
      ]) {
        assert.deepStrictEqual(catchError(() => monitor(...args)).stacktrace, [
          ertsErrorFrame("monitor", Type.list(args), "badopt"),
        ]);
      }
    });

    it("error frame carries the options for a bad type and a bad item", () => {
      for (const [args, cause] of [
        [[atomA, integer1, Type.list()], "badtype"],
        [[processAtom, integer1, Type.list()], undefined],
      ]) {
        assert.deepStrictEqual(catchError(() => monitor(...args)).stacktrace, [
          ertsErrorFrame("monitor", Type.list(args), cause),
        ]);
      }
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const options of [Type.list(), atomA]) {
        assert.throw(
          () => monitor(processAtom, ERTS.INIT_PID, options),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  // On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  // always `hologram_client`.
  describe("monitor_node/2", () => {
    const monitor_node = Erlang["monitor_node/2"];

    const anotherNode = Type.atom("a@host");
    const localNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    it("local node, turned on", () => {
      assertBoxedTrue(monitor_node(localNode, Type.boolean(true)));
    });

    it("local node, turned off", () => {
      assertBoxedTrue(monitor_node(localNode, Type.boolean(false)));
    });

    it("another node", () => {
      assertBoxedError(
        () => monitor_node(anotherNode, Type.boolean(true)),
        "ErlangError",
        buildErlangErrorMsg(":notalive"),
      );
    });

    // The client's message has a hint about the flag that the server's rescue doesn't show.
    it("another node and flag is not a boolean", () => {
      let caught;

      try {
        monitor_node(anotherNode, Type.integer(2));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.kind, Type.atom("error"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("notalive"));
    });

    it("node is not an atom", () => {
      assertBoxedError(
        () => monitor_node(Type.integer(1), Type.boolean(true)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("flag is not a boolean", () => {
      assertBoxedError(
        () => monitor_node(localNode, Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a boolean ('true' or 'false')"),
      );
    });

    it("node is not an atom and flag is not a boolean", () => {
      assertBoxedError(
        () => monitor_node(Type.integer(1), Type.integer(2)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not a boolean ('true' or 'false')"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        monitor_node(anotherNode, Type.boolean(true));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "monitor_node",
          Type.list([anotherNode, Type.boolean(true)]),
        ),
      ]);
    });
  });

  // On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  // always `hologram_client`.
  describe("monitor_node/3", () => {
    const monitor_node = Erlang["monitor_node/3"];

    const allowPassiveConnect = Type.atom("allow_passive_connect");
    const anotherNode = Type.atom("a@host");
    const badOpt = Type.atom("bad");
    const localNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    it("local node, no options", () => {
      assertBoxedTrue(monitor_node(localNode, Type.boolean(true), Type.list()));
    });

    it("local node, allow_passive_connect option", () => {
      assertBoxedTrue(
        monitor_node(
          localNode,
          Type.boolean(true),
          Type.list([allowPassiveConnect]),
        ),
      );
    });

    it("local node, turned off", () => {
      assertBoxedTrue(
        monitor_node(localNode, Type.boolean(false), Type.list()),
      );
    });

    it("another node", () => {
      assertBoxedError(
        () => monitor_node(anotherNode, Type.boolean(true), Type.list()),
        "ErlangError",
        buildErlangErrorMsg(":notalive"),
      );
    });

    // The client's message has a hint about the flag that the server's rescue doesn't show.
    it("another node and flag is not a boolean", () => {
      let caught;

      try {
        monitor_node(anotherNode, Type.integer(2), Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.kind, Type.atom("error"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, Type.atom("notalive"));
    });

    it("another node and unknown option", () => {
      assertBoxedError(
        () =>
          monitor_node(anotherNode, Type.boolean(true), Type.list([badOpt])),
        "ArgumentError",
        buildArgumentErrorMsg(3, "invalid option in list"),
      );
    });

    it("node is not an atom", () => {
      assertBoxedError(
        () => monitor_node(Type.integer(1), Type.boolean(true), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("flag is not a boolean", () => {
      assertBoxedError(
        () => monitor_node(localNode, Type.integer(2), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a boolean ('true' or 'false')"),
      );
    });

    it("unknown option", () => {
      assertBoxedError(
        () =>
          monitor_node(
            localNode,
            Type.boolean(true),
            Type.list([allowPassiveConnect, badOpt]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "invalid option in list"),
      );
    });

    it("option is not an atom", () => {
      assertBoxedError(
        () =>
          monitor_node(
            localNode,
            Type.boolean(true),
            Type.list([Type.integer(1)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "invalid option in list"),
      );
    });

    it("options are not a list", () => {
      assertBoxedError(
        () => monitor_node(localNode, Type.boolean(true), allowPassiveConnect),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("options are an improper list", () => {
      assertBoxedError(
        () =>
          monitor_node(
            localNode,
            Type.boolean(true),
            Type.improperList([allowPassiveConnect, badOpt]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("node, flag and options are all wrong", () => {
      assertBoxedError(
        () =>
          monitor_node(Type.integer(1), Type.integer(2), Type.list([badOpt])),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not a boolean ('true' or 'false')"],
          [3, "invalid option in list"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [anotherNode, Type.boolean(true), Type.list()];
      let caught;

      try {
        monitor_node(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("monitor_node", Type.list(args)),
      ]);
    });

    it("error frame carries the badopt cause for bad options", () => {
      const args = [localNode, Type.boolean(true), Type.list([badOpt])];
      let caught;

      try {
        monitor_node(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("monitor_node", Type.list(args), "badopt"),
      ]);
    });
  });

  describe("monotonic_time/0", () => {
    const monotonic_time = Erlang["monotonic_time/0"];

    it("returns an integer", () => {
      const result = monotonic_time();

      assert.isTrue(Type.isInteger(result));
    });

    it("is monotonic non-decreasing", () => {
      const t1 = Type.integerToBigInt(monotonic_time());
      const t2 = Type.integerToBigInt(monotonic_time());

      assert.isTrue(t2 >= t1);
    });

    describe("client-only behaviour", () => {
      it("uses fast path for small values (< 9_007_199_254 ms / ~104 days)", () => {
        const originalNow = performance.now;

        try {
          // Mock performance.now() to return a small value (1 second)
          performance.now = () => 1000.123456;

          const result = monotonic_time();

          // 1000.123456 ms * 1_000_000 = 1000123456 ns
          assertBoxedStrictEqual(result, Type.integer(1_000_123_456));
        } finally {
          performance.now = originalNow;
        }
      });

      it("uses safe path for large values (>= 9_007_199_254 ms / ~104 days)", () => {
        const originalNow = performance.now;

        try {
          // Mock performance.now() to return a value >= 9_007_199_254 ms (~104 days)
          // 10_000_000_000.5 ms (using .5 to avoid float precision issues)
          performance.now = () => 10_000_000_000.5;

          const result = monotonic_time();

          // 10_000_000_000 ms * 1_000_000 = 10000000000000000 ns (whole part)
          // 0.5 ms * 1_000_000 = 500000 ns (fractional part)
          // Total = 10000000000500000 ns
          assertBoxedStrictEqual(result, Type.integer(10_000_000_000_500_000n));
        } finally {
          performance.now = originalNow;
        }
      });
    });
  });

  describe("monotonic_time/1", () => {
    const monotonic_time = Erlang["monotonic_time/1"];

    it("with valid atom unit", () => {
      const result = monotonic_time(Type.atom("second"));

      assert.isTrue(Type.isInteger(result));
    });

    it("with valid integer unit", () => {
      const result = monotonic_time(Type.integer(1000n));

      assert.isTrue(Type.isInteger(result));
    });

    it("applies time unit conversion", () => {
      const micro = Type.integerToBigInt(
        monotonic_time(Type.atom("microsecond")),
      );
      const nano = Type.integerToBigInt(
        monotonic_time(Type.atom("nanosecond")),
      );

      // Use absolute values since monotonic_time can be negative
      const absMicro = micro >= 0n ? micro : -micro;
      const absNano = nano >= 0n ? nano : -nano;

      // Allow small timing drift between calls
      assert.isTrue(absNano >= absMicro * 999n);
      assert.isTrue(absNano <= absMicro * 1001n + 1000n);
    });

    it("raises ArgumentError when argument is not atom or integer", () => {
      assertBoxedError(
        () => monotonic_time(Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when atom argument is not a valid time unit", () => {
      assertBoxedError(
        () => monotonic_time(Type.atom("invalid")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is 0", () => {
      assertBoxedError(
        () => monotonic_time(Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is negative", () => {
      assertBoxedError(
        () => monotonic_time(Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["monotonic_time/1"](Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("monotonic_time", Type.list([Type.atom("bad")])),
      ]);
    });
  });

  // On the server, node/0 returns `nonode@nohost` if the node is not alive,
  // or the actual node name if it is. On the client it always returns `hologram_client`.
  describe("node/0", () => {
    it("returns local node", () => {
      assert.deepStrictEqual(
        Erlang["node/0"](),
        Type.atom(ERTS.nodeTable.CLIENT_NODE),
      );
    });
  });

  // On the server, the local node's identifiers give `nonode@nohost` if the node is not alive,
  // or the actual node name if it is. On the client they always give `hologram_client`.
  describe("node/1", () => {
    const node = Erlang["node/1"];

    it("local node's PID", () => {
      const term = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(node(term), Type.atom(ERTS.nodeTable.CLIENT_NODE));
    });

    it("another node's PID", () => {
      const term = Type.pid("a@host", [11, 222, 1]);

      assert.deepStrictEqual(node(term), Type.atom("a@host"));
    });

    it("local node's port", () => {
      const term = Type.port(ERTS.nodeTable.CLIENT_NODE, [
        5,
        ERTS.nodeTable.clientCreation,
      ]);

      assert.deepStrictEqual(node(term), Type.atom(ERTS.nodeTable.CLIENT_NODE));
    });

    it("another node's port", () => {
      const term = Type.port("a@host", [5, 1]);

      assert.deepStrictEqual(node(term), Type.atom("a@host"));
    });

    it("local node's reference", () => {
      const term = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [1, 2, 3],
      );

      assert.deepStrictEqual(node(term), Type.atom(ERTS.nodeTable.CLIENT_NODE));
    });

    it("another node's reference", () => {
      const term = Type.reference("a@host", 1, [1, 2, 3]);

      assert.deepStrictEqual(node(term), Type.atom("a@host"));
    });

    it("not a PID, port or reference", () => {
      assertBoxedError(
        () => node(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        node(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("node", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("nodes/0", () => {
    it("returns an empty list", () => {
      assert.deepStrictEqual(Erlang["nodes/0"](), Type.list());
    });
  });

  // On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  // always `hologram_client`. Other tests leave nodes behind on the server, so there the known nodes
  // are checked by membership.
  describe("nodes/1", () => {
    const nodes = Erlang["nodes/1"];

    const localNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("visible", () => {
      assert.deepStrictEqual(nodes(Type.atom("visible")), Type.list());
    });

    it("hidden", () => {
      assert.deepStrictEqual(nodes(Type.atom("hidden")), Type.list());
    });

    it("connected", () => {
      assert.deepStrictEqual(nodes(Type.atom("connected")), Type.list());
    });

    it("this", () => {
      assert.deepStrictEqual(nodes(Type.atom("this")), Type.list([localNode]));
    });

    it("known, with a PID of another node", () => {
      Type.pid("a@host", [11, 222, 1]);

      assert.deepStrictEqual(
        nodes(Type.atom("known")),
        Type.list([Type.atom("a@host"), localNode]),
      );
    });

    it("known, with PIDs of two other nodes", () => {
      Type.pid("b@host", [11, 222, 1]);
      Type.pid("a@host", [11, 222, 1]);

      assert.deepStrictEqual(
        nodes(Type.atom("known")),
        Type.list([Type.atom("b@host"), Type.atom("a@host"), localNode]),
      );
    });

    it("empty list", () => {
      assert.deepStrictEqual(nodes(Type.list()), Type.list());
    });

    it("list of types", () => {
      assert.deepStrictEqual(
        nodes(Type.list([Type.atom("visible"), Type.atom("this")])),
        Type.list([localNode]),
      );
    });

    it("list with a duplicated type", () => {
      assert.deepStrictEqual(
        nodes(Type.list([Type.atom("this"), Type.atom("this")])),
        Type.list([localNode]),
      );
    });

    it("list of types with a node in common", () => {
      Type.pid("a@host", [11, 222, 1]);

      assert.deepStrictEqual(
        nodes(Type.list([Type.atom("this"), Type.atom("known")])),
        Type.list([Type.atom("a@host"), localNode]),
      );
    });

    it("invalid type", () => {
      assertBoxedError(
        () => nodes(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid node type"),
      );
    });

    it("list with an invalid type", () => {
      assertBoxedError(
        () => nodes(Type.list([Type.atom("this"), Type.atom("abc")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("list with an item that isn't an atom", () => {
      assertBoxedError(
        () => nodes(Type.list([Type.integer(1)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("improper list", () => {
      assertBoxedError(
        () => nodes(Type.improperList([Type.atom("this"), Type.atom("known")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("not an atom or a list", () => {
      assertBoxedError(
        () => nodes(Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "not a valid node type or list of valid node types",
        ),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        nodes(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("nodes", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  // On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  // always `hologram_client`. Other tests leave nodes behind on the server, so there the known nodes
  // are checked by membership.
  describe("nodes/2", () => {
    const nodes = Erlang["nodes/2"];

    const connectionId = Type.atom("connection_id");
    const localNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);
    const nodeType = Type.atom("node_type");
    const undefinedAtom = Type.atom("undefined");

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("empty options", () => {
      assert.deepStrictEqual(
        nodes(Type.atom("this"), Type.map()),
        Type.list([Type.tuple([localNode, Type.map()])]),
      );
    });

    it("connection_id", () => {
      assert.deepStrictEqual(
        nodes(
          Type.atom("this"),
          Type.map([[connectionId, Type.boolean(true)]]),
        ),
        Type.list([
          Type.tuple([localNode, Type.map([[connectionId, undefinedAtom]])]),
        ]),
      );
    });

    it("node_type", () => {
      assert.deepStrictEqual(
        nodes(Type.atom("this"), Type.map([[nodeType, Type.boolean(true)]])),
        Type.list([
          Type.tuple([localNode, Type.map([[nodeType, Type.atom("this")]])]),
        ]),
      );
    });

    it("both options", () => {
      assert.deepStrictEqual(
        nodes(
          Type.atom("this"),
          Type.map([
            [connectionId, Type.boolean(true)],
            [nodeType, Type.boolean(true)],
          ]),
        ),
        Type.list([
          Type.tuple([
            localNode,
            Type.map([
              [connectionId, undefinedAtom],
              [nodeType, Type.atom("this")],
            ]),
          ]),
        ]),
      );
    });

    it("options set to false", () => {
      assert.deepStrictEqual(
        nodes(
          Type.atom("this"),
          Type.map([
            [connectionId, Type.boolean(false)],
            [nodeType, Type.boolean(false)],
          ]),
        ),
        Type.list([Type.tuple([localNode, Type.map()])]),
      );
    });

    it("known, with a PID of another node", () => {
      Type.pid("a@host", [11, 222, 1]);

      assert.deepStrictEqual(
        nodes(
          Type.atom("known"),
          Type.map([
            [connectionId, Type.boolean(true)],
            [nodeType, Type.boolean(true)],
          ]),
        ),
        Type.list([
          Type.tuple([
            Type.atom("a@host"),
            Type.map([
              [connectionId, undefinedAtom],
              [nodeType, Type.atom("known")],
            ]),
          ]),
          Type.tuple([
            localNode,
            Type.map([
              [connectionId, undefinedAtom],
              [nodeType, Type.atom("this")],
            ]),
          ]),
        ]),
      );
    });

    it("type with no nodes", () => {
      assert.deepStrictEqual(
        nodes(Type.atom("visible"), Type.map([[nodeType, Type.boolean(true)]])),
        Type.list(),
      );
    });

    it("list of types", () => {
      assert.deepStrictEqual(
        nodes(
          Type.list([Type.atom("visible"), Type.atom("this")]),
          Type.map([[nodeType, Type.boolean(true)]]),
        ),
        Type.list([
          Type.tuple([localNode, Type.map([[nodeType, Type.atom("this")]])]),
        ]),
      );
    });

    it("invalid type", () => {
      assertBoxedError(
        () => nodes(Type.atom("abc"), Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid node type"),
      );
    });

    it("list with an invalid type", () => {
      assertBoxedError(
        () =>
          nodes(Type.list([Type.atom("this"), Type.atom("abc")]), Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("list with an item that isn't an atom", () => {
      assertBoxedError(
        () => nodes(Type.list([Type.integer(1)]), Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("types not an atom or a list", () => {
      assertBoxedError(
        () => nodes(Type.integer(1), Type.map()),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "not a valid node type or list of valid node types",
        ),
      );
    });

    it("improper list of valid types", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.improperList([Type.atom("this"), Type.atom("known")]),
            Type.map(),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("improper list with an invalid tail", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.improperList([Type.atom("this"), Type.atom("abc")]),
            Type.map(),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("improper list of valid types, options not a map", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.improperList([Type.atom("this"), Type.atom("known")]),
            Type.integer(1),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("improper list with an invalid type before the tail", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.improperList([Type.atom("abc"), Type.atom("this")]),
            Type.map(),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list of valid node types"),
      );
    });

    it("improper list with an invalid type before the tail, options not a map", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.improperList([Type.atom("abc"), Type.atom("this")]),
            Type.integer(1),
          ),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a list of valid node types"],
          [2, "not a map"],
        ]),
      );
    });

    it("options not a map", () => {
      assertBoxedError(
        () => nodes(Type.atom("this"), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a map"),
      );
    });

    it("unknown option", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.atom("this"),
            Type.map([[Type.atom("abc"), Type.boolean(true)]]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options in map"),
      );
    });

    it("unknown option next to a valid one", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.atom("this"),
            Type.map([
              [Type.atom("abc"), Type.boolean(true)],
              [Type.atom("node_type"), Type.boolean(true)],
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options in map"),
      );
    });

    it("option key not an atom", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.atom("this"),
            Type.map([[Type.integer(1), Type.boolean(true)]]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options in map"),
      );
    });

    it("option value not a boolean", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.atom("this"),
            Type.map([[Type.atom("node_type"), Type.integer(1)]]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid options in map"),
      );
    });

    it("invalid type, options not a map", () => {
      assertBoxedError(
        () => nodes(Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a valid node type"],
          [2, "not a map"],
        ]),
      );
    });

    it("list with an invalid type, unknown option", () => {
      assertBoxedError(
        () =>
          nodes(
            Type.list([Type.atom("abc")]),
            Type.map([[Type.atom("abc"), Type.boolean(true)]]),
          ),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a list of valid node types"],
          [2, "invalid options in map"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        nodes(Type.atom("abc"), Type.map());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("nodes", Type.list([Type.atom("abc"), Type.map()])),
      ]);
    });
  });

  describe("not/1", () => {
    const not = Erlang["not/1"];

    it("true", () => {
      assert.deepStrictEqual(not(Type.boolean(true)), Type.boolean(false));
    });

    it("false", () => {
      assert.deepStrictEqual(not(Type.boolean(false)), Type.boolean(true));
    });

    it("not boolean", () => {
      assertBoxedError(() => not(atomAbc), "ArgumentError", "argument error");
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["not/1"](Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("not", Type.list([Type.integer(1)])),
      ]);
    });
  });

  describe("open_port/2", () => {
    const open_port = Erlang["open_port/2"];

    const missingProgram = Type.tuple([
      Type.atom("spawn_executable"),
      Type.bitstring("/nosuch_hologram"),
    ]);

    it("program that does not exist", () => {
      assertBoxedError(
        () => open_port(missingProgram, Type.list()),
        "ErlangError",
        buildErlangErrorMsg(":enoent"),
      );
    });

    it("program that does not exist, args option", () => {
      assertBoxedError(
        () =>
          open_port(
            missingProgram,
            Type.list([
              Type.tuple([Type.atom("args"), Type.list([Type.bitstring("a")])]),
            ]),
          ),
        "ErlangError",
        buildErlangErrorMsg(":enoent"),
      );
    });

    it("driver that does not exist", () => {
      assertBoxedError(
        () =>
          open_port(
            Type.tuple([
              Type.atom("spawn_driver"),
              Type.bitstring("nosuch_hologram"),
            ]),
            Type.list(),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid port name"),
      );
    });

    it("name is not a tuple", () => {
      assertBoxedError(
        () => open_port(atomAbc, Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("name is an empty tuple", () => {
      assertBoxedError(
        () => open_port(Type.tuple([]), Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid port name"),
      );
    });

    it("name of an unknown kind", () => {
      assertBoxedError(
        () =>
          open_port(
            Type.tuple([Type.atom("abc"), Type.bitstring("nosuch_hologram")]),
            Type.list(),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid port name"),
      );
    });

    it("args option for a command", () => {
      assertBoxedError(
        () =>
          open_port(
            Type.tuple([Type.atom("spawn"), Type.bitstring("nosuch_hologram")]),
            Type.list([Type.tuple([Type.atom("args"), Type.list()])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "must be spawn_executable"),
      );
    });

    it("directory is not a name", () => {
      assertBoxedError(
        () =>
          open_port(
            missingProgram,
            Type.list([Type.tuple([Type.atom("cd"), integer1])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid port name"),
      );
    });

    it("unknown option", () => {
      assertBoxedError(
        () => open_port(missingProgram, Type.list([atomAbc])),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("options are not a list", () => {
      assertBoxedError(
        () => open_port(missingProgram, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("options are an improper list", () => {
      assertBoxedError(
        () =>
          open_port(
            missingProgram,
            Type.improperList([Type.atom("binary"), Type.atom("eof")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(2, "invalid option in list"),
      );
    });

    it("name is not a tuple and an unknown option", () => {
      assertBoxedError(
        () => open_port(atomAbc, Type.list([atomAbc])),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a tuple"],
          [2, "invalid option in list"],
        ]),
      );
    });

    // Client-only, with no Elixir consistency twin - the BEAM opens a port here.
    it("command", () => {
      assertBoxedError(
        () =>
          open_port(
            Type.tuple([Type.atom("spawn"), Type.bitstring("nosuch_hologram")]),
            Type.list(),
          ),
        "ErlangError",
        buildErlangErrorMsg(":enoent"),
      );
    });

    // Client-only, with no Elixir consistency twin - the BEAM opens a port here.
    it("file descriptors", () => {
      assertBoxedError(
        () =>
          open_port(
            Type.tuple([Type.atom("fd"), integer0, integer1]),
            Type.list(),
          ),
        "ErlangError",
        buildErlangErrorMsg(":einval"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        open_port(Type.tuple([]), Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("open_port", Type.list([Type.tuple([]), Type.list()])),
      ]);
    });

    it("error frame carries args and error_info with the badopt cause", () => {
      let caught;

      try {
        open_port(Type.tuple([]), Type.list([atomAbc]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "open_port",
          Type.list([Type.tuple([]), Type.list([atomAbc])]),
          "badopt",
        ),
      ]);
    });
  });

  describe("or/2", () => {
    const orFun = Erlang["or/2"];

    it("true or true", () => {
      assertBoxedTrue(orFun(Type.boolean(true), Type.boolean(true)));
    });

    it("true or false", () => {
      assertBoxedTrue(orFun(Type.boolean(true), Type.boolean(false)));
    });

    it("false or true", () => {
      assertBoxedTrue(orFun(Type.boolean(false), Type.boolean(true)));
    });

    it("false or false", () => {
      assertBoxedFalse(orFun(Type.boolean(false), Type.boolean(false)));
    });

    it("raises ArgumentError if the first argument is not a boolean", () => {
      assertBoxedError(
        () => orFun(atomAbc, Type.boolean(true)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not a boolean", () => {
      assertBoxedError(
        () => orFun(Type.boolean(true), atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the first argument decides the result but the second is not a boolean", () => {
      assertBoxedError(
        () => orFun(Type.boolean(true), Type.integer(1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        orFun(Type.integer(1), Type.boolean(true));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("or", Type.list([Type.integer(1), Type.boolean(true)])),
      ]);
    });
  });

  describe("phash/2", () => {
    const testedFun = Erlang["phash/2"];

    // The range of 2^32 gives the whole hash.
    const assertHash = (term, expected) =>
      assert.deepStrictEqual(
        testedFun(term, Type.integer(2 ** 32)),
        Type.integer(expected),
      );

    it("atom", () => {
      assertHash(Type.atom("abc"), 26500);
    });

    it("atom with a latin1 character", () => {
      assertHash(Type.atom("é"), 234);
    });

    it("atom with a character beyond latin1", () => {
      assertHash(Type.atom("日本"), 251805805);
    });

    it("atom long enough to wrap the hash", () => {
      assertHash(
        Type.atom("a much longer atom name that overflows the hash twice"),
        8392614,
      );
    });

    it("empty atom", () => {
      assertHash(Type.atom(""), 1);
    });

    it("atom after another term", () => {
      assertHash(Type.tuple([Type.atom("abc")]), 915833699);
    });

    it("zero", () => {
      assertHash(Type.integer(0), 1);
    });

    it("positive integer", () => {
      assertHash(Type.integer(123), 3732090138);
    });

    it("negative integer", () => {
      assertHash(Type.integer(-123), 504357880);
    });

    it("small negative integer", () => {
      assertHash(Type.integer(-5), 4105959050);
    });

    it("-2^27", () => {
      assertHash(Type.integer(-(2 ** 27)), 2147489129);
    });

    it("2^27 - 1", () => {
      assertHash(Type.integer(2 ** 27 - 1), 1192343453);
    });

    it("2^27", () => {
      assertHash(Type.integer(2 ** 27), 2147483673);
    });

    it("-2^27 - 1", () => {
      assertHash(Type.integer(-(2 ** 27) - 1), 3827674398);
    });

    it("2^32", () => {
      assertHash(Type.integer(2 ** 32), 2788898428);
    });

    it("2^64 - 1", () => {
      assertHash(Type.integer(2n ** 64n - 1n), 966800009);
    });

    it("2^64", () => {
      assertHash(Type.integer(2n ** 64n), 2788898428);
    });

    it("negative big integer", () => {
      assertHash(Type.integer(-(2n ** 130n)), 2425773781);
    });

    it("float", () => {
      assertHash(Type.float(1.5), 1073217537);
    });

    it("0.0", () => {
      assertHash(Type.float(0.0), 1);
    });

    it("-0.0, like 0.0", () => {
      assertHash(Type.float(-0.0), 1);
    });

    it("empty binary", () => {
      assertHash(Type.bitstring(""), 1);
    });

    it("binary under 12 bytes", () => {
      assertHash(Type.bitstring("hello"), 476327964);
    });

    it("binary of 12 bytes", () => {
      assertHash(Type.bitstring("hello world!"), 625310646);
    });

    it("binary over 12 bytes", () => {
      assertHash(Type.bitstring("hello world!!"), 3968928950);
    });

    it("binary that isn't text", () => {
      assertHash(Bitstring.fromBytes([1, 2, 255]), 3909090682);
    });

    it("bitstring with leftover bits", () => {
      assertHash(Bitstring.fromBytes([1, 2, 0b00101000], 5), 3363651576);
    });

    it("bitstring under 1 byte", () => {
      assertHash(Bitstring.fromBytes([0b00100000], 3), 1345689961);
    });

    it("empty list", () => {
      assertHash(Type.list(), 2);
    });

    it("byte list", () => {
      assertHash(Type.list([Type.integer(1), Type.integer(2)]), 1096597535);
    });

    it("list with bytes and other items", () => {
      assertHash(
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.atom("a"),
          Type.integer(3),
          Type.integer(256),
        ]),
        793437714,
      );
    });

    it("list with a nested list of bytes and other items", () => {
      assertHash(
        Type.list([
          Type.list([Type.integer(1), Type.atom("a")]),
          Type.integer(2),
          Type.atom("b"),
        ]),
        1582883309,
      );
    });

    it("list with integers next to the byte range", () => {
      assertHash(
        Type.list([Type.integer(255), Type.integer(256), Type.integer(-1)]),
        1958111569,
      );
    });

    it("improper list with a byte", () => {
      assertHash(
        Type.improperList([Type.integer(1), Type.integer(2)]),
        2402949552,
      );
    });

    it("improper list with no bytes", () => {
      assertHash(
        Type.improperList([Type.atom("a"), Type.atom("b")]),
        4159696708,
      );
    });

    it("nested list", () => {
      assertHash(
        Type.list([
          Type.list([Type.integer(1)]),
          Type.list([Type.list([Type.atom("a")]), Type.integer(2)]),
        ]),
        650189165,
      );
    });

    it("empty tuple", () => {
      assertHash(Type.tuple(), 1);
    });

    it("tuple", () => {
      assertHash(
        Type.tuple([Type.integer(1), Type.atom("a"), Type.bitstring("x")]),
        3493925601,
      );
    });

    it("empty map", () => {
      assertHash(Type.map(), 1113425985);
    });

    it("map", () => {
      assertHash(
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
        2251123467,
      );
    });

    it("map with over 32 keys", () => {
      assertHash(
        Type.map(
          Array.from({length: 40}, (_item, i) => [
            Type.integer(i + 1),
            Type.integer((i + 1) * 2),
          ]),
        ),
        1554451579,
      );
    });

    it("nested map", () => {
      assertHash(
        Type.map([
          [Type.atom("a"), Type.map([[Type.atom("b"), Type.integer(1)]])],
          [Type.atom("c"), Type.integer(2)],
        ]),
        2386035241,
      );
    });

    it("map inside a tuple", () => {
      assertHash(
        Type.tuple([
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.integer(2),
        ]),
        3507274550,
      );
    });

    it("pid", () => {
      assertHash(Type.pid("a@host", [11, 5, 1]), 2392405116);
    });

    it("port", () => {
      assertHash(Type.port("a@host", [5, 1]), 3777324194);
    });

    it("port with a number over 2^32", () => {
      assertHash(Type.port("a@host", [5_000_000_007n, 1]), 3443565512);
    });

    it("reference", () => {
      assertHash(Type.reference("a@host", 1, [11, 22, 33]), 1438165552);
    });

    it("capture of an Elixir function", () => {
      assertHash(
        Type.functionCapture("Enum", "map", 2, [], contextFixture()),
        3304570586,
      );
    });

    it("capture of an Erlang function", () => {
      assertHash(
        Type.functionCapture(":lists", "map", 2, [], contextFixture()),
        904024396,
      );
    });

    it("deeply nested list", () => {
      let term = Type.list();

      for (let i = 0; i < 200_000; ++i) {
        term = Type.list([term]);
      }

      assertHash(term, 3299406914);
    });

    it("native record with no fields", () => {
      assertHash(
        nativeRecordFixture([], {name: "empty", fieldNames: []}),
        3313950340,
      );
    });

    it("exported native record", () => {
      assertHash(
        nativeRecordFixture([Type.integer(1)], {
          isExported: true,
          fieldNames: ["x"],
        }),
        2646475405,
      );
    });

    it("non-exported native record", () => {
      assertHash(
        nativeRecordFixture([Type.integer(1)], {
          isExported: false,
          fieldNames: ["x"],
        }),
        3212439024,
      );
    });

    it("small range", () => {
      assert.deepStrictEqual(
        testedFun(atomAbc, Type.integer(1000)),
        Type.integer(500),
      );
    });

    it("range of 1", () => {
      assert.deepStrictEqual(
        testedFun(atomAbc, Type.integer(1)),
        Type.integer(1),
      );
    });

    it("raises ArgumentError if the range is 0", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the range is negative", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the range is not an integer", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the range is over 2^32", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(2 ** 32 + 1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc, integer0);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("phash", Type.list([atomAbc, integer0])),
      ]);
    });

    // These have no Elixir consistency twins.
    describe("client-only behaviour", () => {
      it("binary held as bytes", () => {
        assertHash(Bitstring.fromBytes([104, 101, 108, 108, 111]), 476327964);
      });

      it("ignores the unused low bits of the last byte", () => {
        assertHash(Bitstring.fromBytes([0b00111111], 3), 1345689961);
      });

      // The BEAM's values for funs of a module compiled on OTP 29, whose index and uniq depend on
      // the module's code.
      it("compiled fun with env", () => {
        const env = [integer1, Type.list([integer2, Type.bitstring("x")])];

        assertHash(
          Type.compiledFunction(
            Type.alias("HashFuns"),
            "-a/2-fun-0-",
            1,
            0,
            44881708,
            env,
            () => null,
          ),
          71021321,
        );
      });

      it("compiled fun with no env", () => {
        assertHash(
          Type.compiledFunction(
            Type.alias("HashFuns"),
            "-b/0-fun-0-",
            0,
            1,
            44881708,
            [],
            () => null,
          ),
          3609969593,
        );
      });

      // TODO: remove with the old compiler in #2300.
      it("old compiler's fun hashes the same each time", () => {
        const fun = Type.anonymousFunction(0, [], contextFixture());
        const range = Type.integer(2 ** 32);

        assert.deepStrictEqual(testedFun(fun, range), testedFun(fun, range));
      });

      // The BEAM orders the names and the values by its atom table, so the hash differs from one VM
      // to another.
      // This is its value for a VM that first saw the names in declaration order.
      it("native record takes its fields in declaration order", () => {
        const record = nativeRecordFixture([integer1, integer2, integer3], {
          fieldNames: ["zeta", "alpha", "mid"],
        });

        assertHash(record, 1241611200);
      });
    });
  });

  describe("phash2/1", () => {
    const testedFun = Erlang["phash2/1"];

    it("keeps the low 27 bits of the hash", () => {
      assert.deepStrictEqual(testedFun(Type.list()), Type.integer(113427502));
    });

    it("hash under 2^27", () => {
      assert.deepStrictEqual(testedFun(atomAbc), Type.integer(26499));
    });
  });

  describe("phash2/2", () => {
    const testedFun = Erlang["phash2/2"];

    // The range of 2^32 gives the whole hash.
    const assertHash = (term, expected) =>
      assert.deepStrictEqual(
        testedFun(term, Type.integer(2 ** 32)),
        Type.integer(expected),
      );

    it("atom", () => {
      assertHash(Type.atom("abc"), 26499);
    });

    it("atom with a latin1 character", () => {
      assertHash(Type.atom("é"), 233);
    });

    it("atom with a character beyond latin1", () => {
      assertHash(Type.atom("日本"), 251805804);
    });

    it("atom long enough to wrap the hash", () => {
      assertHash(
        Type.atom("a much longer atom name that overflows the hash twice"),
        8392613,
      );
    });

    it("empty atom", () => {
      assertHash(Type.atom(""), 0);
    });

    it("atom after another term", () => {
      assertHash(Type.tuple([Type.atom("abc")]), 2032039329);
    });

    it("zero", () => {
      assertHash(Type.integer(0), 3175731469);
    });

    it("positive integer", () => {
      assertHash(Type.integer(123), 1784059606);
    });

    it("negative integer", () => {
      assertHash(Type.integer(-123), 2831902324);
    });

    it("-2^27", () => {
      assertHash(Type.integer(-(2 ** 27)), 874979335);
    });

    it("2^27 - 1", () => {
      assertHash(Type.integer(2 ** 27 - 1), 4273352567);
    });

    it("2^27", () => {
      assertHash(Type.integer(2 ** 27), 2562491755);
    });

    it("-2^27 - 1", () => {
      assertHash(Type.integer(-(2 ** 27) - 1), 1418916782);
    });

    it("2^32", () => {
      assertHash(Type.integer(2 ** 32), 2108323275);
    });

    it("2^64 - 1", () => {
      assertHash(Type.integer(2n ** 64n - 1n), 321870806);
    });

    it("2^64", () => {
      assertHash(Type.integer(2n ** 64n), 2519041713);
    });

    it("negative big integer", () => {
      assertHash(Type.integer(-(2n ** 130n)), 552595767);
    });

    it("float", () => {
      assertHash(Type.float(1.5), 2023646235);
    });

    it("0.0", () => {
      assertHash(Type.float(0.0), 423528920);
    });

    it("-0.0, like 0.0", () => {
      assertHash(Type.float(-0.0), 423528920);
    });

    it("empty binary", () => {
      assertHash(Type.bitstring(""), 147926629);
    });

    it("binary under 12 bytes", () => {
      assertHash(Type.bitstring("hello"), 1658093459);
    });

    it("binary of 12 bytes", () => {
      assertHash(Type.bitstring("hello world!"), 965223795);
    });

    it("binary over 12 bytes", () => {
      assertHash(Type.bitstring("hello world!!"), 2552201628);
    });

    it("binary that isn't text", () => {
      assertHash(Bitstring.fromBytes([1, 2, 255]), 2144384101);
    });

    it("bitstring with leftover bits", () => {
      assertHash(Bitstring.fromBytes([1, 2, 0b00101000], 5), 3057004998);
    });

    it("bitstring under 1 byte", () => {
      assertHash(Bitstring.fromBytes([0b00100000], 3), 3965351140);
    });

    it("empty list", () => {
      assertHash(Type.list(), 3468870702);
    });

    it("byte list with no leftover bytes", () => {
      assertHash(
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.integer(4),
        ]),
        1029573448,
      );
    });

    it("byte list with leftover bytes", () => {
      assertHash(
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
          Type.integer(4),
          Type.integer(5),
          Type.integer(6),
        ]),
        3827357235,
      );
    });

    it("list with bytes and other items", () => {
      assertHash(
        Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.atom("a"),
          Type.integer(3),
          Type.integer(256),
        ]),
        1432785149,
      );
    });

    it("list with integers next to the byte range", () => {
      assertHash(
        Type.list([Type.integer(255), Type.integer(256), Type.integer(-1)]),
        3936543069,
      );
    });

    it("improper list with a byte", () => {
      assertHash(
        Type.improperList([Type.integer(1), Type.integer(2)]),
        3844221178,
      );
    });

    it("improper list with no bytes", () => {
      assertHash(
        Type.improperList([Type.atom("a"), Type.atom("b")]),
        2356411656,
      );
    });

    it("nested list", () => {
      assertHash(
        Type.list([
          Type.list([Type.integer(1)]),
          Type.list([Type.list([Type.atom("a")]), Type.integer(2)]),
        ]),
        571479868,
      );
    });

    it("empty tuple", () => {
      assertHash(Type.tuple(), 221703996);
    });

    it("tuple", () => {
      assertHash(
        Type.tuple([Type.integer(1), Type.atom("a"), Type.bitstring("x")]),
        2382252364,
      );
    });

    it("empty map", () => {
      assertHash(Type.map(), 844985373);
    });

    it("map", () => {
      assertHash(
        Type.map([
          [Type.atom("a"), Type.integer(1)],
          [Type.atom("b"), Type.integer(2)],
        ]),
        1982682855,
      );
    });

    it("map with over 32 keys", () => {
      assertHash(
        Type.map(
          Array.from({length: 40}, (_item, i) => [
            Type.integer(i + 1),
            Type.integer((i + 1) * 2),
          ]),
        ),
        1286010967,
      );
    });

    it("nested map", () => {
      assertHash(
        Type.map([
          [Type.atom("a"), Type.map([[Type.atom("b"), Type.integer(1)]])],
          [Type.atom("c"), Type.integer(2)],
        ]),
        2117594629,
      );
    });

    it("map inside a tuple", () => {
      assertHash(
        Type.tuple([
          Type.map([[Type.atom("a"), Type.integer(1)]]),
          Type.integer(2),
        ]),
        674598296,
      );
    });

    it("pid", () => {
      assertHash(Type.pid("a@host", [11, 5, 1]), 3001080532);
    });

    it("port", () => {
      assertHash(Type.port("a@host", [5, 1]), 2004953508);
    });

    it("port with a number over 2^32", () => {
      assertHash(Type.port("a@host", [5_000_000_007n, 1]), 2859030588);
    });

    it("reference", () => {
      assertHash(Type.reference("a@host", 1, [11, 22, 33]), 778779601);
    });

    it("capture of an Elixir function", () => {
      assertHash(
        Type.functionCapture("Enum", "map", 2, [], contextFixture()),
        3561230584,
      );
    });

    it("capture of an Erlang function", () => {
      assertHash(
        Type.functionCapture(":lists", "map", 2, [], contextFixture()),
        840287883,
      );
    });

    it("deeply nested list", () => {
      let term = Type.list();

      for (let i = 0; i < 200_000; ++i) {
        term = Type.list([term]);
      }

      assertHash(term, 4086731718);
    });

    it("native record with no fields", () => {
      assertHash(
        nativeRecordFixture([], {name: "empty", fieldNames: []}),
        318950346,
      );
    });

    it("exported native record", () => {
      assertHash(
        nativeRecordFixture([Type.integer(1)], {
          isExported: true,
          fieldNames: ["x"],
        }),
        104362012,
      );
    });

    it("non-exported native record", () => {
      assertHash(
        nativeRecordFixture([Type.integer(1)], {
          isExported: false,
          fieldNames: ["x"],
        }),
        1393367639,
      );
    });

    it("small range", () => {
      assert.deepStrictEqual(
        testedFun(atomAbc, Type.integer(1000)),
        Type.integer(499),
      );
    });

    it("range of 1", () => {
      assert.deepStrictEqual(
        testedFun(atomAbc, Type.integer(1)),
        Type.integer(0),
      );
    });

    it("raises ArgumentError if the range is 0", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the range is negative", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if the range is not an integer", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the range is over 2^32", () => {
      assertBoxedError(
        () => testedFun(atomAbc, Type.integer(2 ** 32 + 1)),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(atomAbc, integer0);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("phash2", Type.list([atomAbc, integer0])),
      ]);
    });

    // These have no Elixir consistency twins.
    describe("client-only behaviour", () => {
      it("binary held as bytes", () => {
        assertHash(Bitstring.fromBytes([104, 101, 108, 108, 111]), 1658093459);
      });

      it("ignores the unused low bits of the last byte", () => {
        assertHash(Bitstring.fromBytes([0b00111111], 3), 3965351140);
      });

      // The BEAM's values for funs of a module compiled on OTP 29, whose index and uniq depend on
      // the module's code.
      it("compiled fun with env", () => {
        const env = [integer1, Type.list([integer2, Type.bitstring("x")])];

        assertHash(
          Type.compiledFunction(
            Type.alias("HashFuns"),
            "-a/2-fun-0-",
            1,
            0,
            44881708,
            env,
            () => null,
          ),
          1328155673,
        );
      });

      it("compiled fun with no env", () => {
        assertHash(
          Type.compiledFunction(
            Type.alias("HashFuns"),
            "-b/0-fun-0-",
            0,
            1,
            44881708,
            [],
            () => null,
          ),
          4254536645,
        );
      });

      // TODO: remove with the old compiler in #2300.
      it("old compiler's fun hashes the same each time", () => {
        const fun = Type.anonymousFunction(0, [], contextFixture());
        const range = Type.integer(2 ** 32);

        assert.deepStrictEqual(testedFun(fun, range), testedFun(fun, range));
      });

      // The BEAM orders the values by its atom table, so the hash differs from one VM to another.
      // This is its value for a VM that first saw the names in declaration order.
      it("native record takes its fields in declaration order", () => {
        const record = nativeRecordFixture([integer1, integer2, integer3], {
          fieldNames: ["zeta", "alpha", "mid"],
        });

        assertHash(record, 2846863657);
      });
    });
  });

  describe("pid_to_list/1", () => {
    const testedFun = Erlang["pid_to_list/1"];

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("single digit segments", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        1,
        2,
        ERTS.nodeTable.clientCreation,
      ]);
      const result = testedFun(pid);

      // "<0.1.2>" has codepoints [60, 48, 46, 49, 46, 50, 62]
      const expected = Type.list([
        Type.integer(60), // <
        Type.integer(48), // 0
        Type.integer(46), // .
        Type.integer(49), // 1
        Type.integer(46), // .
        Type.integer(50), // 2
        Type.integer(62), // >
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("multi-digit segments", () => {
      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        11,
        222,
        ERTS.nodeTable.clientCreation,
      ]);
      const result = testedFun(pid);

      // "<0.11.222>" has codepoints [60, 48, 46, 49, 49, 46, 50, 50, 50, 62]
      const expected = Type.list([
        Type.integer(60), // <
        Type.integer(48), // 0
        Type.integer(46), // .
        Type.integer(49), // 1
        Type.integer(49), // 1
        Type.integer(46), // .
        Type.integer(50), // 2
        Type.integer(50), // 2
        Type.integer(50), // 2
        Type.integer(62), // >
      ]);

      assert.deepStrictEqual(result, expected);
    });

    it("server node PID", () => {
      const pid = Type.pid("server1", [11, 222, 5]);
      const result = testedFun(pid);

      assert.deepStrictEqual(
        result,
        Bitstring.toCodepoints(Type.bitstring("<1.11.222>")),
      );
    });

    it("not a pid", () => {
      assertBoxedError(
        () => testedFun(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["pid_to_list/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("pid_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("port_call/2", () => {
    const port_call = Erlang["port_call/2"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_call(closedPort, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_call(remotePort, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_call(unknownName, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_call(integer1, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_call(integer1, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_call", Type.list([integer1, atomAbc])),
      ]);
    });
  });

  describe("port_call/3", () => {
    const port_call = Erlang["port_call/3"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_call(closedPort, integer0, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_call(remotePort, integer0, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_call(unknownName, integer0, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_call(integer1, integer0, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("operation is not an integer", () => {
      assertBoxedError(
        () => port_call(closedPort, atomAbc, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("operation is out of range", () => {
      assertBoxedError(
        () => port_call(closedPort, Type.integer(-1), atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("not a port and the operation is not an integer", () => {
      assertBoxedError(
        () => port_call(integer1, atomAbc, atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a port"],
          [2, "not an integer"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_call(integer1, integer0, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_call", Type.list([integer1, integer0, atomAbc])),
      ]);
    });
  });

  describe("port_close/1", () => {
    const port_close = Erlang["port_close/1"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_close(closedPort),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_close(remotePort),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_close(unknownName),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_close(integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_close(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_close", Type.list([integer1])),
      ]);
    });
  });

  describe("port_command/2", () => {
    const port_command = Erlang["port_command/2"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_command(closedPort, dataAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_command(remotePort, dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_command(unknownName, dataAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_command(integer1, dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("data is not iodata", () => {
      assertBoxedError(
        () => port_command(closedPort, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an iodata term"),
      );
    });

    it("not a port and the data is not iodata", () => {
      assertBoxedError(
        () => port_command(integer1, atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a port"],
          [2, "not an iodata term"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_command(integer1, dataAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_command", Type.list([integer1, dataAbc])),
      ]);
    });
  });

  describe("port_command/3", () => {
    const port_command = Erlang["port_command/3"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_command(closedPort, dataAbc, Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("closed local port, valid options", () => {
      assertBoxedError(
        () =>
          port_command(
            closedPort,
            dataAbc,
            Type.list([Type.atom("force"), Type.atom("nosuspend")]),
          ),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_command(remotePort, dataAbc, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_command(unknownName, dataAbc, Type.list()),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_command(integer1, dataAbc, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("data is not iodata", () => {
      assertBoxedError(
        () => port_command(closedPort, atomAbc, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an iodata term"),
      );
    });

    it("unknown option", () => {
      assertBoxedError(
        () => port_command(closedPort, dataAbc, Type.list([atomAbc])),
        "ArgumentError",
        buildArgumentErrorMsg(3, "invalid option in list"),
      );
    });

    it("options are not a list", () => {
      assertBoxedError(
        () => port_command(closedPort, dataAbc, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("options are an improper list", () => {
      assertBoxedError(
        () =>
          port_command(
            closedPort,
            dataAbc,
            Type.improperList([Type.atom("force"), Type.atom("nosuspend")]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("all arguments are invalid", () => {
      assertBoxedError(
        () => port_command(integer1, atomAbc, Type.list([atomAbc])),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a port"],
          [2, "not an iodata term"],
          [3, "invalid option in list"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_command(integer1, dataAbc, Type.list());
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "port_command",
          Type.list([integer1, dataAbc, Type.list()]),
        ),
      ]);
    });

    it("error frame carries args and error_info with the badopt cause", () => {
      let caught;

      try {
        port_command(integer1, dataAbc, Type.list([atomAbc]));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "port_command",
          Type.list([integer1, dataAbc, Type.list([atomAbc])]),
          "badopt",
        ),
      ]);
    });
  });

  describe("port_connect/2", () => {
    const port_connect = Erlang["port_connect/2"];

    const localPid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
      0,
      1,
      ERTS.nodeTable.clientCreation,
    ]);
    const remotePid = Type.pid("a@host", [5, 0, 7]);

    it("closed local port", () => {
      assertBoxedError(
        () => port_connect(closedPort, localPid),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_connect(remotePort, localPid),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_connect(unknownName, localPid),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_connect(integer1, localPid),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("server node PID", () => {
      assertBoxedError(
        () => port_connect(closedPort, remotePid),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a local pid"),
      );
    });

    it("not a PID", () => {
      assertBoxedError(
        () => port_connect(closedPort, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a pid"),
      );
    });

    it("server node port and PID", () => {
      assertBoxedError(
        () => port_connect(remotePort, remotePid),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a local port"],
          [2, "not a local pid"],
        ]),
      );
    });

    it("not a port and not a PID", () => {
      assertBoxedError(
        () => port_connect(integer1, atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a port"],
          [2, "not a pid"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_connect(integer1, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_connect", Type.list([integer1, atomAbc])),
      ]);
    });
  });

  describe("port_control/3", () => {
    const port_control = Erlang["port_control/3"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_control(closedPort, integer0, dataAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_control(remotePort, integer0, dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_control(unknownName, integer0, dataAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_control(integer1, integer0, dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("operation is not an integer", () => {
      assertBoxedError(
        () => port_control(closedPort, atomAbc, dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("operation is out of range", () => {
      assertBoxedError(
        () => port_control(closedPort, Type.integer(-1), dataAbc),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("data is not iodata", () => {
      assertBoxedError(
        () => port_control(closedPort, integer0, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not an iodata term"),
      );
    });

    it("all arguments are invalid", () => {
      assertBoxedError(
        () => port_control(integer1, atomAbc, atomAbc),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not a port"],
          [2, "not an integer"],
          [3, "not an iodata term"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_control(integer1, integer0, dataAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "port_control",
          Type.list([integer1, integer0, dataAbc]),
        ),
      ]);
    });
  });

  describe("port_get_data/1", () => {
    const port_get_data = Erlang["port_get_data/1"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_get_data(closedPort),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_get_data(remotePort),
        "ArgumentError",
        "argument error",
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_get_data(unknownName),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_get_data(integer1),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_get_data(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_get_data", Type.list([integer1])),
      ]);
    });
  });

  describe("port_info/1", () => {
    const port_info = Erlang["port_info/1"];

    it("closed local port", () => {
      const result = port_info(closedPort);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_info(remotePort),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      const result = port_info(unknownName);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_info(integer1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_info(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_info", Type.list([integer1])),
      ]);
    });
  });

  describe("port_info/2", () => {
    const port_info = Erlang["port_info/2"];

    it("closed local port", () => {
      const result = port_info(closedPort, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_info(remotePort, Type.atom("id")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a local port"),
      );
    });

    it("atom that names no port", () => {
      const result = port_info(unknownName, Type.atom("id"));

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_info(integer1, Type.atom("id")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("unknown item, closed local port", () => {
      const result = port_info(closedPort, atomAbc);

      assert.deepStrictEqual(result, Type.atom("undefined"));
    });

    it("unknown item, not a port", () => {
      assertBoxedError(
        () => port_info(integer1, atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_info(integer1, Type.atom("id"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "port_info",
          Type.list([integer1, Type.atom("id")]),
          "badtype",
        ),
      ]);
    });
  });

  describe("port_set_data/2", () => {
    const port_set_data = Erlang["port_set_data/2"];

    it("closed local port", () => {
      assertBoxedError(
        () => port_set_data(closedPort, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("server node port", () => {
      assertBoxedError(
        () => port_set_data(remotePort, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("atom that names no port", () => {
      assertBoxedError(
        () => port_set_data(unknownName, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_set_data(integer1, atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_set_data(integer1, atomAbc);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_set_data", Type.list([integer1, atomAbc])),
      ]);
    });
  });

  describe("port_to_list/1", () => {
    const port_to_list = Erlang["port_to_list/1"];

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("local port", () => {
      const result = port_to_list(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          11,
          ERTS.nodeTable.clientCreation,
        ]),
      );

      assert.deepStrictEqual(result, Type.charlist("#Port<0.11>"));
    });

    it("ID over 2^53", () => {
      const result = port_to_list(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          9007199254740993n,
          ERTS.nodeTable.clientCreation,
        ]),
      );

      assert.deepStrictEqual(
        result,
        Type.charlist("#Port<0.9007199254740993>"),
      );
    });

    it("server node port", () => {
      const result = port_to_list(Type.port("a@host", [5, 7]));

      assert.deepStrictEqual(result, Type.charlist("#Port<1.5>"));
    });

    it("not a port", () => {
      assertBoxedError(
        () => port_to_list(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a port"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        port_to_list(Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("port_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  // Client-only: the BEAM has open ports of its own
  describe("ports/0", () => {
    it("returns an empty list", () => {
      assert.deepStrictEqual(Erlang["ports/0"](), Type.list());
    });
  });

  describe("posixtime_to_universaltime/1", () => {
    const posixtime_to_universaltime = Erlang["posixtime_to_universaltime/1"];
    const universaltime_to_posixtime = Erlang["universaltime_to_posixtime/1"];

    const datetime = (year, month, day, hour, minute, second) =>
      Type.tuple([
        Type.tuple([
          Type.integer(year),
          Type.integer(month),
          Type.integer(day),
        ]),
        Type.tuple([
          Type.integer(hour),
          Type.integer(minute),
          Type.integer(second),
        ]),
      ]);

    it("epoch", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(0)),
        datetime(1970, 1, 1, 0, 0, 0),
      );
    });

    it("time after the epoch", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(1700000000)),
        datetime(2023, 11, 14, 22, 13, 20),
      );
    });

    it("time before the epoch", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(-1)),
        datetime(1969, 12, 31, 23, 59, 59),
      );
    });

    it("start of year 0", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(-62167219200)),
        datetime(-1, 12, 31, 0, 0, 0),
      );
    });

    it("highest time", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(9223372036854775807n)),
        datetime(292277026596, 12, 4, 15, 30, 7),
      );
    });

    it("lowest time", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(-9223372036854775808n)),
        datetime(-292277022657, 1, 26, 8, 29, 52),
      );
    });

    it("leap day", () => {
      assert.deepStrictEqual(
        posixtime_to_universaltime(Type.integer(1709164800)),
        datetime(2024, 2, 29, 0, 0, 0),
      );
    });

    it("round trips with universaltime_to_posixtime/1", () => {
      [
        0,
        1700000000,
        -1,
        -86401,
        951782400,
        -11676096000,
        67767976201996799n,
      ].forEach((time) => {
        const posixtime = Type.integer(time);

        assert.deepStrictEqual(
          universaltime_to_posixtime(posixtime_to_universaltime(posixtime)),
          posixtime,
        );
      });
    });

    it("raises ArgumentError if the argument is above the 64-bit range", () => {
      assertBoxedError(
        () => posixtime_to_universaltime(Type.integer(9223372036854775808n)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the argument is below the 64-bit range", () => {
      assertBoxedError(
        () => posixtime_to_universaltime(Type.integer(-9223372036854775809n)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the argument is a float", () => {
      assertBoxedError(
        () => posixtime_to_universaltime(float1),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the argument is an atom", () => {
      assertBoxedError(
        () => posixtime_to_universaltime(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["posixtime_to_universaltime/1"](atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("posixtime_to_universaltime", Type.list([atomA])),
      ]);
    });
  });

  describe("process_flag/2", () => {
    const process_flag = Erlang["process_flag/2"];
    const trapExit = Type.atom("trap_exit");

    const invalidValueMsg = buildArgumentErrorMsg(
      2,
      "invalid value for this process flag",
    );

    const maxHeapSize = (size, options = {}) =>
      Type.map([
        [Type.atom("size"), Type.integer(size)],
        ...Object.entries({
          error_logger: true,
          include_shared_binaries: false,
          kill: true,
          ...options,
        }).map(([key, value]) => [Type.atom(key), Type.boolean(value)]),
      ]);

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("sets trap_exit and gives its old value", () => {
      const caller = Scheduler.current();

      assertBoxedFalse(process_flag(trapExit, Type.boolean(true)));
      assert.isTrue(caller.trapExit);

      assertBoxedTrue(process_flag(trapExit, Type.boolean(true)));
      assertBoxedTrue(process_flag(trapExit, Type.boolean(false)));
      assert.isFalse(caller.trapExit);

      assertBoxedFalse(process_flag(trapExit, Type.boolean(false)));
    });

    it("sets trap_exit of the process that calls it", () => {
      const process = Scheduler.spawn(() => {
        process_flag(trapExit, Type.boolean(true));
        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.isTrue(process.trapExit);
      assert.isFalse(Scheduler.current().trapExit);
    });

    it("sets the other flags and gives their old values", () => {
      const cases = [
        ["async_dist", Type.boolean(false), Type.boolean(true)],
        ["error_handler", Type.atom("error_handler"), atomA],
        ["fullsweep_after", Type.integer(65535), Type.integer(10)],
        ["max_heap_size", maxHeapSize(0), maxHeapSize(5000)],
        ["message_queue_data", Type.atom("on_heap"), Type.atom("off_heap")],
        ["min_bin_vheap_size", Type.integer(46422), Type.integer(75113)],
        ["min_heap_size", Type.integer(233), Type.integer(376)],
        ["priority", Type.atom("normal"), Type.atom("max")],
        ["save_calls", Type.integer(0), Type.integer(10000)],
        ["scheduler", Type.integer(0), Type.integer(1)],
        ["sensitive", Type.boolean(false), Type.boolean(true)],
      ];

      for (const [name, defaultValue, value] of cases) {
        const flag = Type.atom(name);

        assert.deepStrictEqual(process_flag(flag, value), defaultValue);
        assert.deepStrictEqual(process_flag(flag, defaultValue), value);
        assert.deepStrictEqual(process_flag(flag, value), defaultValue);
      }
    });

    it("sets the flags of the process that calls it", () => {
      const process = Scheduler.spawn(() => {
        process_flag(Type.atom("priority"), Type.atom("high"));
        Scheduler.state.x[0] = process_flag(
          Type.atom("priority"),
          Type.atom("low"),
        );
        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.deepStrictEqual(process.result, Type.atom("high"));
      assert.isNull(process.flags);
      assert.isNull(Scheduler.current().flags);
    });

    it("keeps some values in another form", () => {
      const cases = [
        ["fullsweep_after", 65536, 0],
        ["fullsweep_after", 70000, 4464],
        ["fullsweep_after", 2n ** 59n - 1n, 65535],
        ["min_bin_vheap_size", 0, 46422],
        ["min_bin_vheap_size", 46423, 75113],
        ["min_heap_size", 0, 233],
        ["min_heap_size", 233, 233],
        ["min_heap_size", 234, 376],
        ["min_heap_size", 1000, 1598],
        ["min_heap_size", 1599, 2586],
        ["min_heap_size", 100000, 121536],
        ["min_heap_size", 1000000, 1199557],
        ["min_heap_size", 5000000, 5157867],
      ];

      for (const [name, value, expected] of cases) {
        const flag = Type.atom(name);
        process_flag(flag, Type.integer(value));

        assert.deepStrictEqual(
          process_flag(flag, Type.integer(0)),
          Type.integer(expected),
        );
      }
    });

    it("keeps max_heap_size as the full map, with defaults for the missing keys", () => {
      const flag = Type.atom("max_heap_size");

      const options = Type.map([
        [Type.atom("size"), Type.integer(5000)],
        [Type.atom("kill"), Type.boolean(false)],
        [Type.atom("error_logger"), Type.boolean(false)],
        [Type.atom("include_shared_binaries"), Type.boolean(true)],
        [atomA, integer1],
      ]);

      process_flag(flag, options);

      assert.deepStrictEqual(
        process_flag(flag, Type.integer(6000)),
        maxHeapSize(5000, {
          error_logger: false,
          include_shared_binaries: true,
          kill: false,
        }),
      );

      assert.deepStrictEqual(
        process_flag(flag, Type.integer(0)),
        maxHeapSize(6000),
      );
    });

    it("takes a max_heap_size from the process's min_heap_size up, or 0", () => {
      const maxFlag = Type.atom("max_heap_size");
      const minFlag = Type.atom("min_heap_size");

      // Rounded up to 2586
      process_flag(minFlag, Type.integer(2000));

      assertBoxedError(
        () => process_flag(maxFlag, Type.integer(2585)),
        "ArgumentError",
        invalidValueMsg,
      );

      process_flag(maxFlag, Type.integer(2586));

      // min_heap_size can go above the limit
      process_flag(minFlag, Type.integer(9000));

      assert.deepStrictEqual(
        process_flag(maxFlag, Type.integer(0)),
        maxHeapSize(2586),
      );
    });

    it("counts how many times monitor_nodes was turned on", () => {
      const flag = Type.atom("monitor_nodes");

      const counts = [true, true, true, false, false].map((value) =>
        process_flag(flag, Type.boolean(value)),
      );

      assert.deepStrictEqual(
        counts,
        [0, 1, 2, 3, 0].map((count) => Type.integer(count)),
      );
    });

    it("counts monitor_nodes separately for each set of options", () => {
      const monitorNodes = Type.atom("monitor_nodes");

      const flagWith = (options) =>
        Type.tuple([
          monitorNodes,
          Type.map(
            Object.entries(options).map(([key, value]) => [
              Type.atom(key),
              Type.atom(String(value)),
            ]),
          ),
        ]);

      // The flags in one group share a counter
      const groups = [
        [monitorNodes, Type.tuple([monitorNodes, Type.list()])],
        [
          flagWith({}),
          flagWith({nodedown_reason: false}),
          flagWith({connection_id: false, nodedown_reason: false}),
        ],
        [flagWith({node_type: "all"})],
        [
          flagWith({node_type: "visible"}),
          flagWith({node_type: "visible", connection_id: false}),
        ],
        [flagWith({node_type: "hidden"})],
        [flagWith({nodedown_reason: true})],
        [flagWith({connection_id: true})],
        [flagWith({connection_id: true, nodedown_reason: true})],
        [flagWith({node_type: "all", connection_id: true})],
      ];

      for (const group of groups) {
        group.forEach((flag, index) => {
          assert.deepStrictEqual(
            process_flag(flag, Type.boolean(true)),
            Type.integer(index),
          );
        });
      }

      for (const group of groups) {
        assert.deepStrictEqual(
          process_flag(group[0], Type.boolean(false)),
          Type.integer(group.length),
        );
      }
    });

    it("raises ArgumentError if the monitor_nodes options are invalid", () => {
      const invalidOptions = [
        atomA,
        integer1,
        Type.list([Type.atom("nodedown_reason")]),
        Type.map([[atomA, integer1]]),
        Type.map([[integer1, Type.boolean(true)]]),
        Type.map([[Type.atom("node_type"), atomA]]),
        Type.map([[Type.atom("node_type"), integer1]]),
        Type.map([[Type.atom("connection_id"), integer1]]),
        Type.map([[Type.atom("nodedown_reason"), atomA]]),
      ];

      for (const options of invalidOptions) {
        const flag = Type.tuple([Type.atom("monitor_nodes"), options]);

        assertBoxedError(
          () => process_flag(flag, Type.boolean(true)),
          "ArgumentError",
          invalidValueMsg,
        );
      }

      assert.isNull(Scheduler.current().flags);
    });

    it("raises ArgumentError if the monitor_nodes value is not a boolean", () => {
      const monitorNodes = Type.atom("monitor_nodes");

      const flags = [
        monitorNodes,
        Type.tuple([monitorNodes, Type.list()]),
        Type.tuple([monitorNodes, Type.map()]),
      ];

      for (const flag of flags) {
        assertBoxedError(
          () => process_flag(flag, integer1),
          "ArgumentError",
          invalidValueMsg,
        );
      }

      assert.isNull(Scheduler.current().flags);
    });

    it("raises ArgumentError if the value of another flag is invalid", () => {
      const pastSmall = Type.integer(2n ** 59n);
      const negative = Type.integer(-1);

      const cases = [
        ["async_dist", integer1],
        ["error_handler", integer1],
        ["fullsweep_after", negative],
        ["fullsweep_after", pastSmall],
        ["max_heap_size", atomA],
        ["max_heap_size", negative],
        ["max_heap_size", pastSmall],
        ["max_heap_size", Type.integer(232)],
        ["max_heap_size", Type.map()],
        ["max_heap_size", Type.map([[Type.atom("size"), atomA]])],
        [
          "max_heap_size",
          Type.map([
            [Type.atom("size"), Type.integer(5000)],
            [Type.atom("kill"), integer1],
          ]),
        ],
        ["message_queue_data", Type.atom("mixed")],
        ["min_bin_vheap_size", negative],
        ["min_bin_vheap_size", pastSmall],
        ["min_heap_size", atomA],
        ["min_heap_size", negative],
        ["min_heap_size", pastSmall],
        ["priority", atomA],
        ["priority", integer1],
        ["save_calls", atomA],
        ["save_calls", negative],
        ["save_calls", Type.integer(10001)],
        ["scheduler", negative],
        ["scheduler", atomA],
        ["sensitive", integer1],
      ];

      for (const [name, value] of cases) {
        assertBoxedError(
          () => process_flag(Type.atom(name), value),
          "ArgumentError",
          invalidValueMsg,
        );
      }

      assert.isNull(Scheduler.current().flags);
    });

    // Client-only
    it("raises ArgumentError if a heap size is past the largest one", () => {
      for (const name of ["min_bin_vheap_size", "min_heap_size"]) {
        assertBoxedError(
          () => process_flag(Type.atom(name), Type.integer(885767171276248n)),
          "ArgumentError",
          invalidValueMsg,
        );
      }
    });

    it("raises ArgumentError if the trap_exit value is not a boolean", () => {
      assertBoxedError(
        () => process_flag(trapExit, integer1),
        "ArgumentError",
        invalidValueMsg,
      );
    });

    it("raises ArgumentError if the flag is an unknown atom", () => {
      assertBoxedError(
        () => process_flag(atomA, Type.boolean(true)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid process flag"),
      );
    });

    // Client-only
    it("raises ArgumentError if the flag is the name of a monitor_nodes counter", () => {
      process_flag(
        Type.tuple([Type.atom("monitor_nodes"), Type.map()]),
        Type.boolean(true),
      );

      const [counterName] = Scheduler.current().flags.keys();

      assertBoxedError(
        () => process_flag(Type.atom(counterName), Type.boolean(true)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid process flag"),
      );
    });

    it("raises ArgumentError if the flag is not an atom", () => {
      const flags = [
        integer1,
        Type.tuple([atomA, integer1]),
        Type.tuple([Type.atom("monitor_nodes"), Type.list(), integer1]),
      ];

      for (const flag of flags) {
        assertBoxedError(
          () => process_flag(flag, Type.boolean(true)),
          "ArgumentError",
          buildArgumentErrorMsg(1, "invalid process flag"),
        );
      }
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(
        catchError(() => process_flag(trapExit, integer1)).stacktrace,
        [ertsErrorFrame("process_flag", Type.list([trapExit, integer1]))],
      );

      assert.deepStrictEqual(
        catchError(() => process_flag(atomA, integer1)).stacktrace,
        [
          ertsErrorFrame(
            "process_flag",
            Type.list([atomA, integer1]),
            "badopt",
          ),
        ],
      );

      const saveCalls = Type.atom("save_calls");

      assert.deepStrictEqual(
        catchError(() => process_flag(saveCalls, atomA)).stacktrace,
        [ertsErrorFrame("process_flag", Type.list([saveCalls, atomA]), "none")],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid flag", () => {
      ERTS.scheduler = null;

      for (const flag of [trapExit, atomA]) {
        assert.throw(
          () => process_flag(flag, Type.boolean(true)),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("put/2", () => {
    const get = Erlang["get/1"];
    const put = Erlang["put/2"];

    beforeEach(() => {
      ERTS.processDictionary.clear();
    });

    afterEach(() => {
      // Clears the process dictionary too.
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns :undefined for a missing key", () => {
      assert.deepStrictEqual(put(atomA, integer1), Type.atom("undefined"));
    });

    it("stores the value", () => {
      put(atomA, integer1);
      put(atomB, integer2);

      assert.deepStrictEqual(get(atomA), integer1);
      assert.deepStrictEqual(get(atomB), integer2);
    });

    it("returns a stored nil", () => {
      put(atomA, Type.nil());

      assert.deepStrictEqual(put(atomA, integer1), Type.nil());
    });

    it("returns a stored :undefined", () => {
      put(atomA, Type.atom("undefined"));

      assert.deepStrictEqual(put(atomA, integer1), Type.atom("undefined"));
    });

    it("overwrites the value and returns the previous one", () => {
      put(atomA, integer1);

      assert.deepStrictEqual(put(atomA, integer2), integer1);
      assert.deepStrictEqual(get(atomA), integer2);
    });

    it("treats 1 and 1.0 as different keys", () => {
      put(integer1, atomA);

      assert.deepStrictEqual(put(float1, atomB), Type.atom("undefined"));
      assert.deepStrictEqual(get(integer1), atomA);
      assert.deepStrictEqual(get(float1), atomB);
    });

    it("overwrites the value of a compound key", () => {
      const buildKey = () => Type.tuple([atomA, Type.list([integer1, float2])]);

      put(buildKey(), integer3);

      assert.deepStrictEqual(put(buildKey(), integer4), integer3);
      assert.deepStrictEqual(get(buildKey()), integer4);
    });

    it("leaves the dictionary of another process as it was", () => {
      ERTS.scheduler = Scheduler;
      put(atomA, integer1);

      let results = null;

      Erlang["spawn/1"](
        syncFunFixture([], (_context) => {
          results = [put(atomA, integer2), get(atomA)];
          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(results, [Type.atom("undefined"), integer2]);
      assert.deepStrictEqual(get(atomA), integer1);
    });
  });

  describe("raise/3", () => {
    const raise = Erlang["raise/3"];

    it("raises with the given kind and reason", () => {
      const reason = Type.atom("my_reason");

      let error;

      try {
        raise(Type.atom("throw"), reason, Type.list());
      } catch (e) {
        error = e;
      }

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("throw"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, reason);
    });

    it("normalizes a bare :error reason into an exception struct", () => {
      const reason = Type.atom("badarg");

      let caught;

      try {
        raise(Type.atom("error"), reason, Type.list());
      } catch (e) {
        caught = e;
      }

      assert.instanceOf(caught, HologramBoxedError);
      assert.deepStrictEqual(caught.kind, Type.atom("error"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, reason);
      assert.isTrue(Type.isStruct(caught.struct));
    });

    it("preserves the given stacktrace", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("my_mod"),
          Type.atom("my_fun"),
          Type.integer(2),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("my_file.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(7)]),
          ]),
        ]),
      ]);

      let caught;

      try {
        raise(Type.atom("error"), Type.atom("my_reason"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace, stacktrace);
    });

    it("renders the message of a throw with the given stacktrace", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("my_mod"),
          Type.atom("my_fun"),
          Type.integer(2),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("my_file.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(7)]),
          ]),
        ]),
      ]);

      let caught;

      try {
        raise(Type.atom("throw"), Type.atom("my_reason"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.include(caught.message, "my_file.ex:7:");
    });

    it("derives an error's struct against the given stacktrace", () => {
      const map = Type.map([[Type.atom("a"), Type.integer(1)]]);

      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("maps"),
          Type.atom("get"),
          Type.list([Type.atom("b"), map]),
          Type.list(),
        ]),
      ]);

      let caught;

      try {
        raise(
          Type.atom("error"),
          Type.tuple([Type.atom("badkey"), Type.atom("b")]),
          stacktrace,
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(
        Type.mapGet(caught.struct, Type.atom("term")),
        map,
      );
    });

    it("preserves a stacktrace entry with args in place of arity", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("my_mod"),
          Type.atom("my_fun"),
          Type.list([Type.integer(1), Type.integer(2)]),
          Type.list(),
        ]),
      ]);

      let caught;

      try {
        raise(Type.atom("error"), Type.atom("my_reason"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace, stacktrace);
    });

    it("keeps the reason and the stacktrace when the top entry has an improper list of args", () => {
      const buildStacktrace = (arityOrArgs) =>
        Type.list([
          Type.tuple([
            Type.atom("my_mod"),
            Type.atom("my_fun"),
            arityOrArgs,
            Type.list(),
          ]),
          Type.tuple([
            Type.atom("my_mod"),
            Type.atom("my_caller"),
            Type.integer(3),
            Type.list(),
          ]),
        ]);

      const reason = Type.atom("undef");

      const stacktrace = buildStacktrace(
        Type.improperList([Type.integer(1), Type.integer(2)]),
      );

      const normalizeSpy = sinon.spy(Elixir_Exception, "normalize/3");

      let caught;

      try {
        raise(Type.atom("error"), reason, stacktrace);
      } catch (e) {
        caught = e;
      } finally {
        normalizeSpy.restore();
      }

      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(caught.value, reason);

      assert.equal(caught.stacktrace, stacktrace);

      // Exception.normalize/3 takes the length of args that aren't an arity,
      // which an improper list doesn't have.
      assert.deepStrictEqual(
        normalizeSpy.lastCall.args[2],
        buildStacktrace(Type.integer(0)),
      );
    });

    it("preserves a fun stacktrace entry", () => {
      const fun = Type.anonymousFunction(0, [], contextFixture());

      const stacktrace = Type.list([
        Type.tuple([fun, Type.integer(0), Type.list()]),
      ]);

      let caught;

      try {
        raise(Type.atom("error"), Type.atom("my_reason"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace, stacktrace);
    });

    it("preserves an empty stacktrace", () => {
      const stacktrace = Type.list();

      let caught;

      try {
        raise(Type.atom("error"), Type.atom("my_reason"), stacktrace);
      } catch (e) {
        caught = e;
      }

      assert.equal(caught.stacktrace, stacktrace);
    });

    it("returns :badarg when the kind is not a valid exception class", () => {
      const result = raise(
        Type.atom("not_a_kind"),
        Type.atom("my_reason"),
        Type.list(),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when the stacktrace is not a list", () => {
      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        Type.atom("not_a_list"),
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when the stacktrace is an improper list", () => {
      const stacktrace = Type.improperList([
        Type.tuple([
          Type.atom("my_mod"),
          Type.atom("my_fun"),
          Type.integer(0),
          Type.list(),
        ]),
        Type.atom("tail"),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a stacktrace entry is not a tuple", () => {
      const stacktrace = Type.list([Type.atom("not_a_tuple")]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a stacktrace entry's module is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.integer(123),
          Type.atom("my_fun"),
          Type.integer(0),
          Type.list(),
        ]),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a stacktrace entry's function is not an atom", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("my_mod"),
          Type.integer(123),
          Type.integer(0),
          Type.list(),
        ]),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a stacktrace entry's location is not a list", () => {
      const stacktrace = Type.list([
        Type.tuple([
          Type.atom("my_mod"),
          Type.atom("my_fun"),
          Type.integer(0),
          Type.atom("bad_location"),
        ]),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a stacktrace entry has an invalid size", () => {
      const stacktrace = Type.list([
        Type.tuple([Type.atom("my_mod"), Type.atom("my_fun")]),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });

    it("returns :badarg when a 3-element stacktrace entry's first element is not a fun", () => {
      const stacktrace = Type.list([
        Type.tuple([Type.atom("my_mod"), Type.integer(0), Type.list()]),
      ]);

      const result = raise(
        Type.atom("error"),
        Type.atom("my_reason"),
        stacktrace,
      );

      assert.deepStrictEqual(result, Type.atom("badarg"));
    });
  });

  describe("read_timer/1", () => {
    const read_timer = Erlang["read_timer/1"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function startTimer() {
      return Erlang["send_after/3"](Type.integer(100), ERTS.INIT_PID, message);
    }

    it("returns the milliseconds left and keeps the timer running", () => {
      const ref = startTimer();
      clock.tick(40);

      assert.deepStrictEqual(read_timer(ref), Type.integer(60));

      clock.tick(61);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("returns false if the timer has fired", () => {
      const ref = startTimer();
      clock.tick(101);

      assertBoxedFalse(read_timer(ref));
    });

    it("returns false if the reference was never a timer", () => {
      assertBoxedFalse(read_timer(Erlang["make_ref/0"]()));
    });

    it("raises ArgumentError if the argument is not a reference", () => {
      assertBoxedError(
        () => read_timer(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("error frame carries args and error_info without a cause", () => {
      assert.deepStrictEqual(catchError(() => read_timer(atomA)).stacktrace, [
        ertsErrorFrame("read_timer", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => read_timer(Erlang["make_ref/0"]()),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("read_timer/2", () => {
    const read_timer = Erlang["read_timer/2"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function startTimer() {
      return Erlang["send_after/3"](Type.integer(100), ERTS.INIT_PID, message);
    }

    // Builds the options from [name, boolean] pairs.
    function buildOptions(...pairs) {
      return Type.keywordList(
        pairs.map(([name, value]) => [Type.atom(name), Type.boolean(value)]),
      );
    }

    function buildReply(ref, result) {
      return Type.tuple([Type.atom("read_timer"), ref, result]);
    }

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => read_timer(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );
    }

    it("returns the milliseconds left and keeps the timer running", () => {
      const ref = startTimer();

      for (const options of [Type.list(), buildOptions(["async", false])]) {
        assert.deepStrictEqual(read_timer(ref, options), Type.integer(100));
      }

      clock.tick(101);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("returns ok and sends the milliseconds left with {async, true}", () => {
      const ref = startTimer();

      assert.deepStrictEqual(
        read_timer(ref, buildOptions(["async", true])),
        Type.atom("ok"),
      );

      clock.tick(101);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        buildReply(ref, Type.integer(100)),
        message,
      ]);
    });

    it("returns ok and sends false with {async, true} if there is no active timer", () => {
      const ref = Erlang["make_ref/0"]();

      assert.deepStrictEqual(
        read_timer(ref, buildOptions(["async", true])),
        Type.atom("ok"),
      );

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        buildReply(ref, Type.boolean(false)),
      ]);
    });

    it("raises ArgumentError if the first argument is not a reference", () => {
      assertInvalid([atomA, Type.list()], [[1, "not a reference"]]);
    });

    it("raises ArgumentError if the options are not a list", () => {
      assertInvalid([startTimer(), atomA], [[2, "not a list"]]);
    });

    it("raises ArgumentError if the options include {info, _}", () => {
      const ref = startTimer();

      for (const value of [true, false]) {
        assertInvalid(
          [ref, buildOptions(["async", true], ["info", value])],
          [[2, "invalid option in list"]],
        );
      }

      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("error frame carries args and error_info without a cause", () => {
      const args = [atomA, Type.list([atomB])];

      assert.deepStrictEqual(catchError(() => read_timer(...args)).stacktrace, [
        ertsErrorFrame("read_timer", Type.list(args)),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => read_timer(Erlang["make_ref/0"](), Type.list()),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("ref_to_list/1", () => {
    const ref_to_list = Erlang["ref_to_list/1"];

    beforeEach(() => {
      ERTS.nodeTable.reset();
    });

    it("reference for local node", () => {
      const reference = Type.reference(
        ERTS.nodeTable.CLIENT_NODE,
        ERTS.nodeTable.clientCreation,
        [3, 2, 1],
      );

      const result = ref_to_list(reference);
      const expected = Type.charlist("#Ref<0.1.2.3>");

      assert.deepStrictEqual(result, expected);
    });

    it("not a reference", () => {
      assertBoxedError(
        () => ref_to_list(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["ref_to_list/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("ref_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("register/2", () => {
    const register = Erlang["register/2"];
    const whereis = Erlang["whereis/1"];
    const name = Type.atom("my_name_to_register");
    const otherName = Type.atom("my_other_name_to_register");

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => register(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );
    }

    function endedPid() {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      return process.pid;
    }

    function waitingPid() {
      return Scheduler.spawn(() => Scheduler.pause(() => null), []).pid;
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("registers the process itself and returns true", () => {
      assertBoxedTrue(register(name, ERTS.INIT_PID));
      assert.strictEqual(whereis(name), ERTS.INIT_PID);
    });

    it("registers another process and returns true", () => {
      const pid = waitingPid();

      assertBoxedTrue(register(name, pid));
      assert.strictEqual(whereis(name), pid);
    });

    it("takes nil, true and false as names", () => {
      for (const specialName of [
        Type.nil(),
        Type.boolean(true),
        Type.boolean(false),
      ]) {
        assertBoxedTrue(register(specialName, ERTS.INIT_PID));
        assert.strictEqual(whereis(specialName), ERTS.INIT_PID);

        Erlang["unregister/1"](specialName);
      }
    });

    it("gives a process a new name after its name is unregistered", () => {
      register(name, ERTS.INIT_PID);
      Erlang["unregister/1"](name);

      assertBoxedTrue(register(otherName, ERTS.INIT_PID));
      assert.strictEqual(whereis(otherName), ERTS.INIT_PID);
    });

    it("takes the name of an ended process", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      register(name, process.pid);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      assertBoxedTrue(register(name, ERTS.INIT_PID));
      assert.strictEqual(whereis(name), ERTS.INIT_PID);
    });

    it("raises ArgumentError if the name is not an atom", () => {
      assertInvalid([integer1, ERTS.INIT_PID], [[1, "not an atom"]]);
    });

    it("raises ArgumentError if the name is undefined", () => {
      assertInvalid(
        [Type.atom("undefined"), ERTS.INIT_PID],
        [[1, "'undefined' is not a valid name"]],
      );
    });

    it("raises ArgumentError if the second argument is not a PID or a port", () => {
      assertInvalid([name, integer1], [[2, "not a pid or port"]]);
      assertInvalid([name, name], [[2, "not a pid or port"]]);
    });

    it("raises ArgumentError if the PID is of another node", () => {
      // The same segments as the root process's PID, so only the node tells them apart.
      const pid = Type.pid("my_node@my_host", ERTS.INIT_PID.segments);

      assertInvalid([name, pid], [[2, "not a local pid"]]);
    });

    it("raises ArgumentError if the port is of another node", () => {
      assertInvalid([name, remotePort], [[2, "not a local port"]]);
    });

    // The BEAM blames the name here, since the node is the local one.
    it("raises ArgumentError if the PID is of another creation of the local node", () => {
      const [id, serial, creation] = ERTS.INIT_PID.segments;

      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        id,
        serial,
        creation + 1,
      ]);

      assertInvalid([name, pid], [[1, "name is in use"]]);
    });

    // The BEAM blames the name here, since the port is a local one.
    it("raises ArgumentError if the port is closed", () => {
      assertInvalid([name, closedPort], [[1, "name is in use"]]);
    });

    it("raises ArgumentError that reports both invalid arguments", () => {
      assertInvalid(
        [integer1, integer2],
        [
          [1, "not an atom"],
          [2, "not a pid or port"],
        ],
      );
    });

    it("raises ArgumentError if the process has ended", () => {
      assertInvalid(
        [name, endedPid()],
        [[2, "the pid does not refer to an existing process"]],
      );
    });

    it("raises ArgumentError if the process already has a name", () => {
      register(name, ERTS.INIT_PID);

      for (const newName of [name, otherName]) {
        assertInvalid(
          [newName, ERTS.INIT_PID],
          [[2, "this process or port already has a name"]],
        );
      }

      assert.strictEqual(whereis(name), ERTS.INIT_PID);
      assert.deepStrictEqual(whereis(otherName), Type.atom("undefined"));
    });

    it("raises ArgumentError if another process has the name", () => {
      const pid = waitingPid();
      register(name, pid);

      assertInvalid([name, ERTS.INIT_PID], [[1, "name is in use"]]);
      assert.strictEqual(whereis(name), pid);
    });

    it("blames the name if it's invalid and the process has ended", () => {
      assertInvalid(
        [Type.atom("undefined"), endedPid()],
        [[1, "'undefined' is not a valid name"]],
      );
    });

    it("blames the ended process if the name is taken too", () => {
      register(name, ERTS.INIT_PID);

      assertInvalid(
        [name, endedPid()],
        [[2, "the pid does not refer to an existing process"]],
      );
    });

    it("blames the process that has a name if the name is taken too", () => {
      register(name, waitingPid());
      register(otherName, ERTS.INIT_PID);

      assertInvalid(
        [name, ERTS.INIT_PID],
        [[2, "this process or port already has a name"]],
      );
    });

    it("error frame carries args and error_info with the none cause for invalid arguments", () => {
      assert.deepStrictEqual(
        catchError(() => register(integer1, integer2)).stacktrace,
        [ertsErrorFrame("register", Type.list([integer1, integer2]), "none")],
      );
    });

    it("error frame carries args and error_info with the notalive cause for an ended process", () => {
      const pid = endedPid();

      assert.deepStrictEqual(catchError(() => register(name, pid)).stacktrace, [
        ertsErrorFrame("register", Type.list([name, pid]), "notalive"),
      ]);
    });

    it("error frame carries args and error_info with the registered_name cause for a process that has a name", () => {
      register(otherName, ERTS.INIT_PID);

      assert.deepStrictEqual(
        catchError(() => register(name, ERTS.INIT_PID)).stacktrace,
        [
          ertsErrorFrame(
            "register",
            Type.list([name, ERTS.INIT_PID]),
            "registered_name",
          ),
        ],
      );
    });

    it("error frame carries args and error_info with the none cause for a taken name", () => {
      register(name, waitingPid());

      assert.deepStrictEqual(
        catchError(() => register(name, ERTS.INIT_PID)).stacktrace,
        [ertsErrorFrame("register", Type.list([name, ERTS.INIT_PID]), "none")],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [name, ERTS.INIT_PID],
        [integer1, integer2],
      ]) {
        assert.throw(
          () => register(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("registered/0", () => {
    const registered = Erlang["registered/0"];
    const name1 = Type.atom("my_registered_name_1");
    const name2 = Type.atom("my_registered_name_2");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns the names of all processes that have one", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.register(name1, Scheduler.current());
      Scheduler.register(name2, process);

      const result = registered();

      assert.isTrue(Type.isProperList(result));
      assert.sameDeepMembers(Type.listToArray(result), [name1, name2]);
    });

    it("includes nil as a name", () => {
      Scheduler.register(Type.nil(), Scheduler.current());

      assert.deepStrictEqual(registered(), Type.list([Type.nil()]));
    });

    it("leaves out an unregistered name", () => {
      Scheduler.register(name1, Scheduler.current());
      Erlang["unregister/1"](name1);

      assert.deepStrictEqual(registered(), Type.list());
    });

    it("leaves out the name of an ended process", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.register(name1, process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(registered(), Type.list());
    });

    // Client-only: some processes always have a name on the BEAM.
    it("returns an empty list when no process has a name", () => {
      assert.deepStrictEqual(registered(), Type.list());
    });

    // Client-only
    it("returns an empty list when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.deepStrictEqual(registered(), Type.list());
    });
  });

  describe("rem/2", () => {
    const testedFun = Erlang["rem/2"];

    it("returns remainder of positive integers", () => {
      const result = testedFun(Type.integer(10), Type.integer(3));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("returns remainder with negative dividend and positive divisor", () => {
      const result = testedFun(Type.integer(-10), Type.integer(3));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("returns remainder with positive dividend and negative divisor", () => {
      const result = testedFun(Type.integer(10), Type.integer(-3));

      assert.deepStrictEqual(result, Type.integer(1));
    });

    it("returns remainder with negative integers", () => {
      const result = testedFun(Type.integer(-10), Type.integer(-3));

      assert.deepStrictEqual(result, Type.integer(-1));
    });

    it("returns remainder of a big integer", () => {
      const result = testedFun(Type.integer(2n ** 60n + 5n), Type.integer(8));

      assert.deepStrictEqual(result, Type.integer(5));
    });

    it("returns 0 when dividend is evenly divisible", () => {
      const result = testedFun(Type.integer(12), Type.integer(4));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns 0 when dividend is 0", () => {
      const result = testedFun(Type.integer(0), Type.integer(5));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns 0 when dividend is 1", () => {
      const result = testedFun(Type.integer(42), Type.integer(1));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("returns 0 when dividend is -1", () => {
      const result = testedFun(Type.integer(42), Type.integer(-1));

      assert.deepStrictEqual(result, Type.integer(0));
    });

    it("raises ArithmeticError when dividend is 0", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.integer(0)),
        "ArithmeticError",
        "bad argument in arithmetic expression: rem(5, 0)",
      );
    });

    it("raises ArithmeticError if the first argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.float(5.5), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: rem(5.5, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is a float", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.float(2.5)),
        "ArithmeticError",
        "bad argument in arithmetic expression: rem(5, 2.5)",
      );
    });

    it("raises ArithmeticError if the first argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc"), Type.integer(2)),
        "ArithmeticError",
        "bad argument in arithmetic expression: rem(:abc, 2)",
      );
    });

    it("raises ArithmeticError if the second argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.integer(5), Type.atom("abc")),
        "ArithmeticError",
        "bad argument in arithmetic expression: rem(5, :abc)",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        testedFun(Type.integer(5), Type.integer(0));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("rem", Type.list([Type.integer(5), Type.integer(0)])),
      ]);
    });
  });

  describe("round/1", () => {
    const testedFun = Erlang["round/1"];

    it("rounds positive float with fractional part less than 0.5 down", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, integer1);
    });

    it("rounds positive float with fractional part greater than 0.5 up", () => {
      const result = testedFun(Type.float(1.67));

      assert.deepStrictEqual(result, integer2);
    });

    it("rounds positive float with fractional part equal to 0.5 away from zero (up)", () => {
      const result = testedFun(Type.float(5.5));

      assert.deepStrictEqual(result, integer6);
    });

    it("rounds negative float with fractional part less than 0.5 up toward zero", () => {
      const result = testedFun(Type.float(-1.23));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("rounds negative float with fractional part greater than 0.5 down away from zero", () => {
      const result = testedFun(Type.float(-1.67));
      const expected = Type.integer(-2);

      assert.deepStrictEqual(result, expected);
    });

    it("rounds negative float with fractional part equal to 0.5 away from zero (down)", () => {
      const result = testedFun(Type.float(-5.5));
      const expected = Type.integer(-6);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps positive float without fractional part unchanged", () => {
      const result = testedFun(Type.float(1.0));

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative float without fractional part unchanged", () => {
      const result = testedFun(Type.float(-1.0));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps signed negative zero float unchanged", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps signed positive zero float unchanged", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps unsigned zero float unchanged", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("rounds 0.5 away from zero", () => {
      const result = testedFun(Type.float(0.5));

      assert.deepStrictEqual(result, integer1);
    });

    it("rounds -0.5 away from zero", () => {
      const result = testedFun(Type.float(-0.5));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("keeps positive integer unchanged", () => {
      const result = testedFun(integer1);

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative integer unchanged", () => {
      const integer = Type.integer(-1);
      const result = testedFun(integer);

      assert.deepStrictEqual(result, integer);
    });

    it("keeps zero integer unchanged", () => {
      const result = testedFun(integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("handles MAX_SAFE_INTEGER float", () => {
      // Number.MAX_SAFE_INTEGER == 9_007_199_254_740_991
      const result = testedFun(Type.float(9_007_199_254_740_991.0));
      const expected = Type.integer(9_007_199_254_740_991n);

      assert.deepStrictEqual(result, expected);
    });

    it("handles MIN_SAFE_INTEGER float", () => {
      // Number.MIN_SAFE_INTEGER == -9_007_199_254_740_991
      const result = testedFun(Type.float(-9_007_199_254_740_991.0));
      const expected = Type.integer(-9_007_199_254_740_991n);

      assert.deepStrictEqual(result, expected);
    });

    it("handles large float that loses precision", () => {
      // This demonstrates that float representation limits apply before rounding
      // 36_028_797_018_963_969.0 cannot be represented exactly as a float
      // It's stored as 36_028_797_018_963_968.0
      // eslint-disable-next-line no-loss-of-precision
      const result = testedFun(Type.float(36_028_797_018_963_969.0));
      const expected = Type.integer(36_028_797_018_963_968n);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["round/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("round", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("self/0", () => {
    const self = Erlang["self/0"];

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    // Client-only: the BEAM has no code that runs outside a process.
    it("returns the root process's PID outside a spawned process", () => {
      assert.strictEqual(self(), ERTS.INIT_PID);
    });

    it("returns the process's own PID inside a spawned process", () => {
      const process = Scheduler.spawn(() => {
        Scheduler.state.x[0] = self();
        return Scheduler.state.stack.pop();
      }, []);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, process.pid);
    });

    // Client-only: a build without pausable execution runs everything in the root process.
    it("returns the root process's PID when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.strictEqual(self(), ERTS.INIT_PID);
    });
  });

  describe("send/2", () => {
    const send = Erlang["send/2"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    // Runs the entry block in a new process until it ends or waits, and returns the process.
    function runProcess(entry) {
      const process = Scheduler.spawn(entry, []);
      Scheduler.run();

      return process;
    }

    // Sends the message to a destination that drops it, and checks that nothing else happens.
    function assertDropped(dest) {
      assert.strictEqual(send(dest, message), message);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    }

    function assertInvalidDestination(dest) {
      assertBoxedError(
        () => send(dest, message),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid destination"),
      );
    }

    // Registers a new process that keeps living under the name, and returns the process.
    function registerProcess(name) {
      const process = runProcess(() => Scheduler.pause(() => null));
      Scheduler.register(name, process);

      return process;
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("sends to the process itself", () => {
      assert.strictEqual(send(Erlang["self/0"](), message), message);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("sends to another process", () => {
      const process = runProcess(() => Scheduler.pause(() => null));

      assert.strictEqual(send(process.pid, message), message);
      assert.deepStrictEqual(process.mailbox, [message]);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("wakes a process waiting for a message", () => {
      const process = runProcess(() =>
        Scheduler.waitForMessage(() => {
          Scheduler.state.x[0] = Scheduler.peekMessage();
          Scheduler.removeMessage();

          return Scheduler.state.stack.pop();
        }),
      );

      assert.strictEqual(process.status, "waiting");

      send(process.pid, message);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, message);
    });

    it("sends to a registered name", () => {
      const name = Type.atom("my_name_to_send_to");
      const process = registerProcess(name);

      assert.strictEqual(send(name, message), message);
      assert.deepStrictEqual(process.mailbox, [message]);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("sends to the name of the process itself", () => {
      const name = Type.atom("my_name_to_send_to");
      Scheduler.register(name, Scheduler.current());

      assert.strictEqual(send(name, message), message);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("sends to a registered name on the local node", () => {
      const name = Type.atom("my_name_to_send_to");
      const process = registerProcess(name);
      const dest = Type.tuple([name, Erlang["node/0"]()]);

      assert.strictEqual(send(dest, message), message);
      assert.deepStrictEqual(process.mailbox, [message]);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("sends to an alias", () => {
      const ref = Erlang["alias/1"](Type.list());

      assert.strictEqual(send(ref, message), message);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("drops a message to an alias of an ended process", () => {
      let ref = null;

      const process = runProcess(() => {
        ref = Erlang["alias/1"](Type.list());
        return Scheduler.state.stack.pop();
      });

      assert.strictEqual(process.status, "done");

      assertDropped(ref);
    });

    it("drops a message to an ended process", () => {
      const process = runProcess(() => Scheduler.state.stack.pop());
      assert.strictEqual(process.status, "done");

      assertDropped(process.pid);
    });

    it("drops a message to a PID of another node", () => {
      // The same segments as the root process's PID, so only the node tells them apart.
      assertDropped(Type.pid("my_node@my_host", ERTS.INIT_PID.segments));
    });

    it("drops a message to a reference", () => {
      assertDropped(Erlang["make_ref/0"]());
    });

    it("drops a message to a port", () => {
      assertDropped(
        Type.port(ERTS.nodeTable.CLIENT_NODE, [
          11,
          ERTS.nodeTable.clientCreation,
        ]),
      );
    });

    it("drops a message to an unregistered name on the local node", () => {
      assertDropped(
        Type.tuple([Type.atom("my_unregistered_name"), Erlang["node/0"]()]),
      );
    });

    it("drops a message to a name on another node", () => {
      assertDropped(
        Type.tuple([
          Type.atom("my_unregistered_name"),
          Type.atom("my_node@my_host"),
        ]),
      );
    });

    it("drops a message to a name on another node if the name is registered on the local one", () => {
      const name = Type.atom("my_name_to_send_to");
      Scheduler.register(name, Scheduler.current());

      assertDropped(Type.tuple([name, Type.atom("my_node@my_host")]));
    });

    it("drops a message to undefined on the local node", () => {
      assertDropped(Type.tuple([Type.atom("undefined"), Erlang["node/0"]()]));
    });

    it("raises ArgumentError if the destination is an unregistered name", () => {
      assertInvalidDestination(Type.atom("my_unregistered_name"));
    });

    it("raises ArgumentError if the name of the destination is no longer registered", () => {
      const name = Type.atom("my_name_to_send_to");
      Scheduler.register(name, Scheduler.current());
      Scheduler.unregister(name);

      assertInvalidDestination(name);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("raises ArgumentError if the destination is the name of an ended process", () => {
      const name = Type.atom("my_name_to_send_to");
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.register(name, process);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      assertInvalidDestination(name);
    });

    it("raises ArgumentError if the destination is undefined", () => {
      assertInvalidDestination(Type.atom("undefined"));
    });

    it("raises ArgumentError if the destination is an integer", () => {
      assertInvalidDestination(integer1);
    });

    it("raises ArgumentError if the destination is a port of another node", () => {
      assertInvalidDestination(remotePort);
    });

    it("raises ArgumentError if the name in a tuple is not an atom", () => {
      assertInvalidDestination(Type.tuple([integer1, Erlang["node/0"]()]));
    });

    it("raises ArgumentError if the node in a tuple is not an atom", () => {
      assertInvalidDestination(Type.tuple([atomA, integer1]));
    });

    it("raises ArgumentError if the destination is a 3-element tuple", () => {
      assertInvalidDestination(Type.tuple([atomA, atomB, atomC]));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        send(integer1, atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("send", Type.list([integer1, atomA])),
      ]);
    });

    // Client-only: the trace is the BEAM's own on the server.
    it("an error has no frame of the private port", () => {
      const privatePort = Erlang["_send/3"];
      Erlang["_send/3"] = wrapPort("_send", 3);

      try {
        const error = raiseWithFrames(() => {
          CallStack.push(buildFrame("my_module", "my_fun"));
          wrapPort("send", 2)(integer1, message);
        });

        assert.deepStrictEqual(
          error.stacktrace.map((frame) => frame.function),
          ["send", "my_fun"],
        );
      } finally {
        Erlang["_send/3"] = privatePort;
      }
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid destination", () => {
      const expectedMessage =
        "client processes need pausable execution, which is off";

      ERTS.scheduler = null;

      assert.throw(
        () => send(ERTS.INIT_PID, message),
        HologramInterpreterError,
        expectedMessage,
      );

      assert.throw(
        () => send(integer1, message),
        HologramInterpreterError,
        expectedMessage,
      );
    });
  });

  describe("send/3", () => {
    const send = Erlang["send/3"];

    const message = Type.tuple([Type.atom("my_message"), integer1]);
    const name = Type.atom("my_name_to_send_to");
    const noconnect = Type.atom("noconnect");
    const nosuspend = Type.atom("nosuspend");
    const ok = Type.atom("ok");
    const priority = Type.atom("priority");

    const clientNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);
    const otherNode = Type.atom("a@host");

    const validOptions = [
      Type.list(),
      Type.list([noconnect]),
      Type.list([nosuspend]),
      Type.list([priority]),
      Type.list([noconnect, nosuspend, priority, noconnect]),
    ];

    const mailbox = () => Scheduler.current().mailbox;

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("sends to each kind of local destination, with each option", () => {
      Scheduler.register(name, Scheduler.current());

      for (const options of validOptions) {
        for (const dest of [
          ERTS.INIT_PID,
          name,
          Type.tuple([name, clientNode]),
          Erlang["alias/1"](Type.list()),
        ]) {
          assert.deepStrictEqual(send(dest, message, options), ok);
          assert.deepStrictEqual(mailbox(), [message]);

          Scheduler.takeMessage(Scheduler.current(), () => true);
        }
      }
    });

    it("sends to another process", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      assert.deepStrictEqual(send(process.pid, message, Type.list()), ok);
      assert.deepStrictEqual(process.mailbox, [message]);
      assert.deepStrictEqual(mailbox(), []);
    });

    it("a reply alias takes one message", () => {
      const ref = Erlang["alias/1"](Type.list([Type.atom("reply")]));

      assert.deepStrictEqual(send(ref, message, Type.list()), ok);
      assert.deepStrictEqual(send(ref, message, Type.list()), ok);
      assert.deepStrictEqual(mailbox(), [message]);
    });

    it("drops a message to a destination of the client's node that is gone, with each option", () => {
      const ended = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      for (const options of validOptions) {
        for (const dest of [
          ended.pid,
          Type.pid(ERTS.nodeTable.CLIENT_NODE, [0, 0, 7]),
          Erlang["make_ref/0"](),
          Type.reference(ERTS.nodeTable.CLIENT_NODE, 7, [1, 2, 3]),
          closedPort,
          otherCreationPort,
          Type.tuple([Type.atom("my_unregistered_name"), clientNode]),
          Type.tuple([Type.atom("undefined"), clientNode]),
        ]) {
          assert.deepStrictEqual(send(dest, message, options), ok);
        }
      }

      assert.deepStrictEqual(mailbox(), []);
    });

    it("drops a message to another node, and returns noconnect with that option", () => {
      Scheduler.register(name, Scheduler.current());

      for (const dest of [
        // The same segments as the root process's PID, so only the node tells them apart.
        Type.pid("a@host", ERTS.INIT_PID.segments),
        Type.reference("a@host", 7, [1, 2, 3]),
        Type.tuple([name, otherNode]),
      ]) {
        assert.deepStrictEqual(
          validOptions.map((options) => send(dest, message, options)),
          [ok, noconnect, ok, ok, noconnect],
        );
      }

      assert.deepStrictEqual(mailbox(), []);
    });

    it("raises ArgumentError if the destination is invalid", () => {
      for (const dest of [
        integer1,
        Type.atom("my_unregistered_name"),
        Type.atom("undefined"),
        remotePort,
        Type.tuple([integer1, clientNode]),
        Type.tuple([atomA, integer1]),
        Type.tuple([atomA, atomB, atomC]),
      ]) {
        for (const options of validOptions) {
          assertBoxedError(
            () => send(dest, message, options),
            "ArgumentError",
            buildArgumentErrorMsg(1, "invalid destination"),
          );
        }
      }
    });

    it("raises ArgumentError if an option is invalid", () => {
      for (const option of [
        atomA,
        integer1,
        Type.tuple([priority, Type.boolean(true)]),
      ]) {
        assertBoxedError(
          () => send(ERTS.INIT_PID, message, Type.list([noconnect, option])),
          "ArgumentError",
          buildArgumentErrorMsg(3, "invalid option in list"),
        );
      }

      assert.deepStrictEqual(mailbox(), []);
    });

    it("raises ArgumentError if the options are not a proper list", () => {
      for (const [options, text] of [
        [atomA, "not a list"],
        [Type.improperList([noconnect, nosuspend]), "not a proper list"],
      ]) {
        assertBoxedError(
          () => send(ERTS.INIT_PID, message, options),
          "ArgumentError",
          buildArgumentErrorMsg(3, text),
        );
      }

      assert.deepStrictEqual(mailbox(), []);
    });

    it("checks the options before the destination", () => {
      const args = [integer1, message, Type.list([atomA])];

      assert.deepStrictEqual(catchError(() => send(...args)).stacktrace, [
        ertsErrorFrame("send", Type.list(args), "badopt"),
      ]);
    });

    it("error frame carries the options for an invalid destination", () => {
      const args = [integer1, message, Type.list()];

      assert.deepStrictEqual(catchError(() => send(...args)).stacktrace, [
        ertsErrorFrame("send", Type.list(args)),
      ]);
    });

    // Client-only: the trace is the BEAM's own on the server.
    it("an error has no frame of the private port", () => {
      const privatePort = Erlang["_send/3"];
      Erlang["_send/3"] = wrapPort("_send", 3);

      try {
        for (const options of [Type.list(), Type.list([atomA])]) {
          const error = raiseWithFrames(() => {
            CallStack.push(buildFrame("my_module", "my_fun"));
            wrapPort("send", 3)(integer1, message, options);
          });

          assert.deepStrictEqual(
            error.stacktrace.map((frame) => frame.function),
            ["send", "my_fun"],
          );
        }
      } finally {
        Erlang["_send/3"] = privatePort;
      }
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => send(ERTS.INIT_PID, message, Type.list()),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("send_after/3", () => {
    const send_after = Erlang["send_after/3"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => send_after(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );

      assert.strictEqual(clock.countTimers(), 0);
    }

    it("sends the message itself at the given time, not before", () => {
      clock.tick(50);
      const ref = send_after(Type.integer(100), ERTS.INIT_PID, message);

      assert.isTrue(Type.isReference(ref));
      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(99);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);

      clock.tick(2);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
      assert.isNull(Scheduler.readTimer(ref));
    });

    it("sends to another process", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();

      send_after(integer10, process.pid, message);
      clock.tick(11);

      assert.deepStrictEqual(process.mailbox, [message]);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("doesn't send the message before it returns if the time is 0", () => {
      send_after(integer0, ERTS.INIT_PID, message);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);

      clock.tick(1);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("gives each timer its own reference", () => {
      const ref1 = send_after(integer10, ERTS.INIT_PID, message);
      const ref2 = send_after(integer10, ERTS.INIT_PID, message);

      assertBoxedFalse(Erlang["=:=/2"](ref1, ref2));
    });

    it("returns a reference but sets no timer if the process has ended", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();
      assert.strictEqual(process.status, "done");

      const ref = send_after(integer10, process.pid, message);

      assert.isTrue(Type.isReference(ref));
      assert.isNull(Scheduler.readTimer(ref));
      assert.strictEqual(clock.countTimers(), 0);
    });

    it("sends to a registered name", () => {
      const name = Type.atom("my_name_to_send_after_to");
      Scheduler.register(name, Scheduler.current());

      send_after(integer10, name, message);
      clock.tick(11);

      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("sets a timer for an unregistered name, and drops the message", () => {
      const ref = send_after(
        integer10,
        Type.atom("my_unregistered_name"),
        message,
      );

      assert.strictEqual(Scheduler.readTimer(ref), 10);

      clock.tick(11);
      assert.isNull(Scheduler.readTimer(ref));
      assert.deepStrictEqual(Scheduler.current().mailbox, []);
    });

    it("accepts a time that ends by the end of the clock", () => {
      clock.tick(100);

      const ref = send_after(
        Type.integer(9_223_372_034_900),
        ERTS.INIT_PID,
        message,
      );

      assert.strictEqual(Scheduler.readTimer(ref), 9_223_372_034_900);
    });

    it("raises ArgumentError if the time ends after the end of the clock", () => {
      clock.tick(100);

      assertInvalid(
        [Type.integer(9_223_372_034_901), ERTS.INIT_PID, message],
        [[1, "exceeds the maximum supported time value"]],
      );
    });

    it("raises ArgumentError if the time is larger than 64 bits", () => {
      assertInvalid(
        [Type.integer(2n ** 80n), ERTS.INIT_PID, message],
        [[1, "exceeds the maximum supported time value"]],
      );
    });

    it("raises ArgumentError if the time is negative", () => {
      assertInvalid(
        [Type.integer(-1), ERTS.INIT_PID, message],
        [[1, "out of range"]],
      );
    });

    it("raises ArgumentError if the time is not an integer", () => {
      assertInvalid([float1, ERTS.INIT_PID, message], [[1, "not an integer"]]);
    });

    it("raises ArgumentError if the destination is a PID of another node", () => {
      // The same segments as the root process's PID, so only the node tells them apart.
      const pid = Type.pid("my_node@my_host", ERTS.INIT_PID.segments);

      assertInvalid([integer1, pid, message], [[2, "not a local pid"]]);
    });

    // The BEAM blames no argument here, since the node is the local one.
    it("raises ArgumentError if the destination is a PID of another creation of the local node", () => {
      const [id, serial, creation] = ERTS.INIT_PID.segments;

      const pid = Type.pid(ERTS.nodeTable.CLIENT_NODE, [
        id,
        serial,
        creation + 1,
      ]);

      assertBoxedError(
        () => send_after(integer1, pid, message),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the destination is a {name, node} tuple", () => {
      const dest = Type.tuple([atomA, Erlang["node/0"]()]);

      assertInvalid([integer1, dest, message], [[2, "not a pid or an atom"]]);
    });

    it("raises ArgumentError if the destination is a reference", () => {
      assertInvalid(
        [integer1, Erlang["make_ref/0"](), message],
        [[2, "not a pid or an atom"]],
      );
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertInvalid(
        [atomA, integer5, message],
        [
          [1, "not an integer"],
          [2, "not a pid or an atom"],
        ],
      );
    });

    it("error frame carries args and error_info with the cause for an invalid time", () => {
      // The destination is invalid too, but the time is checked first.
      const args = [Type.integer(-1), integer5, atomA];

      assert.deepStrictEqual(catchError(() => send_after(...args)).stacktrace, [
        ertsErrorFrame("send_after", Type.list(args), "time"),
      ]);
    });

    it("error frame carries args and error_info without a cause for an invalid destination", () => {
      const args = [integer1, integer5, atomA];

      assert.deepStrictEqual(catchError(() => send_after(...args)).stacktrace, [
        ertsErrorFrame("send_after", Type.list(args)),
      ]);
    });

    // Client-only
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "send_after",
        [atomA, atomB, atomC],
        "_start_timer",
        5,
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [integer1, ERTS.INIT_PID, message],
        [atomA, integer5, message],
      ]) {
        assert.throw(
          () => send_after(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("send_after/4", () => {
    const send_after = Erlang["send_after/4"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);
    const relative = Type.keywordList([
      [Type.atom("abs"), Type.boolean(false)],
    ]);
    const absolute = Type.keywordList([[Type.atom("abs"), Type.boolean(true)]]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
      clock.tick(1_000);
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => send_after(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );

      assert.strictEqual(clock.countTimers(), 0);
    }

    // Sets a timer with the given time and options, and returns the milliseconds it has left.
    function timeLeft(time, options) {
      return Scheduler.readTimer(
        send_after(Type.integer(time), ERTS.INIT_PID, message, options),
      );
    }

    it("takes a relative time if there are no options", () => {
      assert.strictEqual(timeLeft(5_000, Type.list()), 5_000);
    });

    it("takes a relative time with {abs, false}", () => {
      assert.strictEqual(timeLeft(5_000, relative), 5_000);
    });

    it("takes an Erlang monotonic time with {abs, true}", () => {
      assert.strictEqual(timeLeft(6_000, absolute), 5_000);
    });

    it("uses the last one if an option is repeated", () => {
      const [abs, yes, no] = ["abs", "true", "false"].map(Type.atom);

      const lastRelative = Type.keywordList([
        [abs, yes],
        [abs, no],
      ]);

      const lastAbsolute = Type.keywordList([
        [abs, no],
        [abs, yes],
      ]);

      assert.strictEqual(timeLeft(6_000, lastRelative), 6_000);
      assert.strictEqual(timeLeft(6_000, lastAbsolute), 5_000);
    });

    it("sends the message itself at an absolute time", () => {
      send_after(Type.integer(1_100), ERTS.INIT_PID, message, absolute);

      clock.tick(99);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);

      clock.tick(2);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("sends the message at once, but after it returns, if an absolute time has passed", () => {
      send_after(Type.integer(900), ERTS.INIT_PID, message, absolute);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);

      clock.tick(1);
      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    it("accepts an absolute time at the start and at the end of the clock", () => {
      assert.strictEqual(timeLeft(0, absolute), 0);
      assert.strictEqual(
        timeLeft(9_223_372_035_000, absolute),
        9_223_372_034_000,
      );
    });

    it("raises ArgumentError if an absolute time is before the start of the clock", () => {
      assertInvalid(
        [Type.integer(-1), ERTS.INIT_PID, message, absolute],
        [[1, "out of range"]],
      );
    });

    it("raises ArgumentError if an absolute time is after the end of the clock", () => {
      assertInvalid(
        [Type.integer(9_223_372_035_001), ERTS.INIT_PID, message, absolute],
        [[1, "exceeds the maximum supported time value"]],
      );
    });

    it("raises ArgumentError if a relative time is negative", () => {
      assertInvalid(
        [Type.integer(-1), ERTS.INIT_PID, message, relative],
        [[1, "out of range"]],
      );
    });

    it("raises ArgumentError if the destination is invalid", () => {
      assertInvalid(
        [integer1, integer5, message, Type.list()],
        [[2, "not a pid or an atom"]],
      );
    });

    // The BEAM reports the options, the 4th argument, as the 3rd one.
    it("raises ArgumentError if the options are not a list", () => {
      assertInvalid(
        [integer1, ERTS.INIT_PID, message, atomA],
        [[3, "not a list"]],
      );
    });

    it("raises ArgumentError if the options are not a proper list", () => {
      const options = Type.improperList([
        Type.tuple([Type.atom("abs"), Type.boolean(true)]),
        atomX,
      ]);

      assertInvalid(
        [integer1, ERTS.INIT_PID, message, options],
        [[3, "not a proper list"]],
      );
    });

    it("raises ArgumentError if an option is invalid", () => {
      const abs = Type.atom("abs");
      const yes = Type.boolean(true);

      for (const option of [
        abs,
        Type.tuple([abs]),
        Type.tuple([abs, integer1]),
        Type.tuple([abs, Type.nil()]),
        Type.tuple([abs, yes, yes]),
        Type.tuple([atomA, yes]),
        Type.tuple([Type.bitstring("abs"), yes]),
      ]) {
        assertInvalid(
          [
            integer1,
            ERTS.INIT_PID,
            message,
            Type.list([Type.tuple([abs, yes]), option]),
          ],
          [[3, "invalid option in list"]],
        );
      }
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertInvalid(
        [atomA, integer5, message, Type.list([atomB])],
        [
          [1, "not an integer"],
          [2, "not a pid or an atom"],
          [3, "invalid option in list"],
        ],
      );
    });

    it("raises ArgumentError that doesn't report a time past the end of the clock next to invalid options", () => {
      assertInvalid(
        [Type.integer(2n ** 80n), ERTS.INIT_PID, message, Type.list([atomA])],
        [[3, "invalid option in list"]],
      );
    });

    it("error frame carries args and error_info with the cause for invalid options", () => {
      // The time and the destination are invalid too, but the options are checked first.
      const args = [Type.integer(-1), integer5, atomA, Type.list([atomB])];

      assert.deepStrictEqual(catchError(() => send_after(...args)).stacktrace, [
        ertsErrorFrame("send_after", Type.list(args), "badopt"),
      ]);
    });

    it("error frame carries args and error_info with the cause for an invalid time", () => {
      const args = [Type.integer(-1), integer5, atomA, Type.list()];

      assert.deepStrictEqual(catchError(() => send_after(...args)).stacktrace, [
        ertsErrorFrame("send_after", Type.list(args), "time"),
      ]);
    });

    it("error frame carries args and error_info without a cause for an invalid destination", () => {
      const args = [integer1, integer5, atomA, Type.list()];

      assert.deepStrictEqual(catchError(() => send_after(...args)).stacktrace, [
        ertsErrorFrame("send_after", Type.list(args)),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [integer1, ERTS.INIT_PID, message, Type.list()],
        [atomA, integer5, message, atomB],
      ]) {
        assert.throw(
          () => send_after(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  // On the server, the local node is `nonode@nohost` if the node is not alive. On the client it's
  // always `hologram_client`.
  describe("set_cookie/2", () => {
    const set_cookie = Erlang["set_cookie/2"];

    const cookie = Type.atom("my_cookie");
    const localNode = Type.atom(ERTS.nodeTable.CLIENT_NODE);

    it("local node", () => {
      assertBoxedError(
        () => set_cookie(localNode, cookie),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the node name is not part of a distributed system",
        ),
      );
    });

    // On the server it's the local node's name, so the "local node" test there covers it
    it("nonode@nohost", () => {
      assertBoxedError(
        () => set_cookie(Type.atom("nonode@nohost"), cookie),
        "ArgumentError",
        buildArgumentErrorMsg(
          1,
          "the node name is not part of a distributed system",
        ),
      );
    });

    it("another node", () => {
      assertBoxedError(
        () => set_cookie(Type.atom("a@host"), cookie),
        "ErlangError",
        buildErlangErrorMsg(":distribution_not_started"),
      );
    });

    it("node is not an atom", () => {
      assertBoxedError(
        () => set_cookie(Type.integer(1), cookie),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("cookie is not an atom", () => {
      assertBoxedError(
        () => set_cookie(Type.atom("a@host"), Type.integer(2)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("local node and cookie is not an atom", () => {
      assertBoxedError(
        () => set_cookie(localNode, Type.integer(2)),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "the node name is not part of a distributed system"],
          [2, "not an atom"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        set_cookie(Type.integer(1), cookie);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("set_cookie", Type.list([Type.integer(1), cookie])),
      ]);
    });
  });

  describe("setelement/3", () => {
    const setelement = Erlang["setelement/3"];

    it("replaces a middle element", () => {
      const result = setelement(integer2, tuple3, atomA);

      assert.deepStrictEqual(result, Type.tuple([integer1, atomA, integer3]));
    });

    it("replaces the first element", () => {
      const result = setelement(integer1, tuple2, atomA);

      assert.deepStrictEqual(result, Type.tuple([atomA, integer2]));
    });

    it("replaces the last element", () => {
      const result = setelement(integer2, tuple2, atomA);

      assert.deepStrictEqual(result, Type.tuple([integer1, atomA]));
    });

    it("raises ArgumentError if the first argument is not an integer", () => {
      assertBoxedError(
        () => setelement(atomB, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is not a tuple", () => {
      assertBoxedError(
        () => setelement(integer1, atomB, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not a tuple"),
      );
    });

    it("raises ArgumentError if the index is larger than the size of the tuple", () => {
      assertBoxedError(
        () => setelement(integer3, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("raises ArgumentError if the index is not positive", () => {
      assertBoxedError(
        () => setelement(integer0, tuple2, atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["setelement/3"](
          Type.integer(0),
          Type.tuple([Type.atom("a")]),
          Type.atom("x"),
        );
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "setelement",
          Type.list([
            Type.integer(0),
            Type.tuple([Type.atom("a")]),
            Type.atom("x"),
          ]),
        ),
      ]);
    });
  });

  describe("setnode/2", () => {
    const setnode = Erlang["setnode/2"];

    it("plausible args", () => {
      assertBoxedError(
        () => setnode(Type.atom("a@host"), integer1),
        "ArgumentError",
        "argument error",
      );
    });

    it("args of wrong types", () => {
      assertBoxedError(
        () => setnode(integer1, atomA),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        setnode(Type.atom("a@host"), integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("setnode", Type.list([Type.atom("a@host"), integer1])),
      ]);
    });
  });

  describe("spawn/1", () => {
    const spawn = Erlang["spawn/1"];

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;

      // A failed process logs its error.
      sinon.stub(console, "error");
    });

    afterEach(() => {
      sinon.restore();
      Scheduler.reset();
      ERTS.scheduler = null;
      delete globalThis.Erlang_Spawn_Test;
    });

    function assertNotAFun(term) {
      assertBoxedError(
        () => spawn(term),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a fun"),
      );
    }

    it("returns a new PID each time", () => {
      const fun = syncFunFixture([], (_context) => atomA);
      const spawnedPid1 = spawn(fun);
      const spawnedPid2 = spawn(fun);

      assert.isTrue(Type.isPid(spawnedPid1));
      assert.isTrue(Type.isPid(spawnedPid2));
      assertBoxedFalse(Erlang["=:=/2"](spawnedPid1, spawnedPid2));
      assertBoxedFalse(Erlang["=:=/2"](spawnedPid1, Erlang["self/0"]()));
    });

    // Client-only: on the BEAM the order of two processes isn't defined.
    it("runs the fun after the caller, on a microtask", async () => {
      let calls = 0;

      spawn(
        syncFunFixture([], (_context) => {
          ++calls;
          return atomA;
        }),
      );

      assert.strictEqual(calls, 0);

      await Promise.resolve();

      assert.strictEqual(calls, 1);
    });

    // Client-only, like the test above.
    it("runs the fun after the current process when called from inside a process", () => {
      const events = [];

      const innerFun = syncFunFixture([], (_context) => {
        events.push("inner");
        return atomA;
      });

      spawn(
        syncFunFixture([], (_context) => {
          events.push("outer start");
          spawn(innerFun);
          events.push("outer end");

          return atomA;
        }),
      );

      Scheduler.run();

      assert.deepStrictEqual(events, ["outer start", "outer end", "inner"]);
    });

    // Client-only: the BEAM drops the result.
    it("ends the process with the fun's result", () => {
      const pid = spawn(syncFunFixture([], (_context) => integer123));
      const process = Scheduler.lookup(pid);

      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.strictEqual(process.result, integer123);
      sinon.assert.notCalled(console.error);
    });

    it("runs the fun as the process with the returned PID", () => {
      const parent = Erlang["self/0"]();

      const pid = spawn(
        syncFunFixture([], (_context) =>
          Erlang["send/2"](parent, Erlang["self/0"]()),
        ),
      );

      Scheduler.run();

      assert.deepStrictEqual(Scheduler.current().mailbox, [pid]);
    });

    it("fails only the spawned process if the fun raises", () => {
      const fun = syncFunFixture([], (_context) =>
        Interpreter.raiseError("RuntimeError", "my message"),
      );

      assertFailsOnlySpawned(spawn(fun), "RuntimeError", "my message");
    });

    it("fails only the spawned process if the fun takes args", () => {
      const fun = syncFunFixture(["x"], (context) => context.vars.x);

      assertFailsOnlySpawned(
        spawn(fun),
        "BadArityError",
        buildBadArityErrorMsg(fun, []),
      );
    });

    it("fails only the spawned process if the argument is a tuple of two atoms", () => {
      const arg = Type.tuple([
        Type.alias("Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1"),
        Type.atom("fun_0"),
      ]);

      assertFailsOnlySpawned(
        spawn(arg),
        "BadFunctionError",
        buildBadFunctionErrorMsg(arg),
      );
    });

    // Client-only: nothing on the server waits. The promise never settles, since a function given up
    // on would otherwise run on.
    it("fails only the spawned process if the fun waits", () => {
      const fun = syncFunFixture([], (_context) => new Promise(() => {}));

      assertFailsOnlySpawned(
        spawn(fun),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          "the anonymous function in MyModule",
          "it was called from code that can't wait for it",
        ),
      );
    });

    // Client-only: how a process waits.
    it("runs a fun that can pause as pausable code", () => {
      const pid = spawn(
        Type.compiledFunction(
          Type.atom("spawn_test"),
          "pause",
          0,
          0,
          12345,
          [atomA, atomB],
          definePausableFixture(2),
        ),
      );

      const process = Scheduler.lookup(pid);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      Scheduler.resume(process, [integer1]);
      Scheduler.run();

      assert.strictEqual(process.status, "done");

      assert.deepStrictEqual(
        process.result,
        Type.tuple([atomA, atomB, integer1]),
      );
    });

    it("raises ArgumentError if the argument is an integer", () => {
      assertNotAFun(integer1);
    });

    it("raises ArgumentError if the first element of a tuple is not an atom", () => {
      assertNotAFun(Type.tuple([integer1, atomA]));
    });

    it("raises ArgumentError if the second element of a tuple is not an atom", () => {
      assertNotAFun(Type.tuple([atomA, integer1]));
    });

    it("raises ArgumentError if the argument is a 3-element tuple", () => {
      assertNotAFun(Type.tuple([atomA, atomB, atomC]));
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        spawn(integer1);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("spawn", Type.list([integer1])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      const fun = syncFunFixture([], (_context) => atomA);

      ERTS.scheduler = null;

      for (const arg of [fun, integer1]) {
        assert.throw(
          () => spawn(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("spawn/3", () => {
    const spawn = Erlang["spawn/3"];

    const module = Type.alias(
      "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
    );

    const fun = Type.atom("fun_0");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;

      // A failed process logs its error.
      sinon.stub(console, "error");
    });

    afterEach(() => {
      sinon.restore();
      Scheduler.reset();
      ERTS.scheduler = null;
      delete globalThis.Erlang_Spawn_Test;
    });

    it("calls the function with the args in a new process", () => {
      const parent = Erlang["self/0"]();
      const message = Type.atom("my_message");

      const pid = spawn(
        Type.atom("erlang"),
        Type.atom("send"),
        Type.list([parent, message]),
      );

      assert.isTrue(Type.isPid(pid));
      assertBoxedFalse(Erlang["=:=/2"](pid, parent));

      Scheduler.run();

      assert.deepStrictEqual(Scheduler.current().mailbox, [message]);
    });

    // Client-only: on the BEAM the order of two processes isn't defined, and the result is dropped.
    it("runs the function after the caller, on a microtask, and ends with its result", async () => {
      const pid = spawn(
        module,
        Type.atom("fun_2"),
        Type.list([integer3, integer4]),
      );

      const process = Scheduler.lookup(pid);

      assert.strictEqual(process.status, "runnable");

      await Promise.resolve();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.integer(7));
      sinon.assert.notCalled(console.error);
    });

    it("fails only the spawned process if the function doesn't exist", () => {
      assertFailsOnlySpawned(
        spawn(module, Type.atom("nonexistent_fun"), list1),
        "UndefinedFunctionError",
        buildUndefinedFunctionErrorMsg(module, "nonexistent_fun", 2),
      );
    });

    // Client-only: nothing on the server waits. The promise never settles, since a function given up
    // on would otherwise run on.
    it("fails only the spawned process if the function waits", () => {
      Interpreter.defineErlangFunction(
        "spawn_test",
        "wait",
        0,
        () => new Promise(() => {}),
      );

      assertFailsOnlySpawned(
        spawn(Type.atom("spawn_test"), Type.atom("wait"), Type.list()),
        "Hologram.MisuseError",
        buildCantWaitErrorMsg(
          ":spawn_test.wait/0",
          "it was called from code that can't wait for it",
        ),
      );
    });

    // Client-only: how a process waits.
    it("runs a function that can pause as pausable code", () => {
      definePausableFixture(2);

      const pid = spawn(
        Type.atom("spawn_test"),
        Type.atom("pause"),
        Type.list([atomA, atomB]),
      );

      const process = Scheduler.lookup(pid);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      Scheduler.resume(process, [integer1]);
      Scheduler.run();

      assert.strictEqual(process.status, "done");

      assert.deepStrictEqual(
        process.result,
        Type.tuple([atomA, atomB, integer1]),
      );
    });

    // Client-only: how a process waits.
    it("runs a function that can pause as pausable code when erlang:apply/2 calls it", () => {
      definePausableFixture(0);

      const pausableFun = Interpreter.buildFunctionCapture(
        Type.atom("spawn_test"),
        Type.atom("pause"),
        0,
      );

      const pid = spawn(
        Type.atom("erlang"),
        Type.atom("apply"),
        Type.list([pausableFun, Type.list()]),
      );

      const process = Scheduler.lookup(pid);

      Scheduler.run();
      assert.strictEqual(process.status, "waiting");

      Scheduler.resume(process, [integer1]);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(process.result, Type.tuple([integer1]));
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => spawn(integer123, fun, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => spawn(module, integer123, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not a list", () => {
      assertBoxedError(
        () => spawn(module, fun, integer123),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument is not a proper list", () => {
      assertBoxedError(
        () =>
          spawn(
            module,
            Type.atom("fun_2"),
            Type.improperList([integer1, integer2]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertBoxedError(
        () => spawn(integer1, integer2, integer3),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not an atom"],
          [3, "not a list"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.atom("m"), Type.atom("f"), Type.atom("bad")];
      let caught;

      try {
        spawn(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("spawn", Type.list(args)),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [module, fun, Type.list()],
        [integer1, integer2, integer3],
      ]) {
        assert.throw(
          () => spawn(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("spawn_link/3", () => {
    const spawnLink = Erlang["spawn_link/3"];
    const boom = Type.atom("boom");
    const erlang = Type.atom("erlang");

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("links the new process to the caller before it runs", () => {
      const parent = Scheduler.current();
      const pid = spawnLink(erlang, Type.atom("is_atom"), Type.list([atomA]));
      const process = Scheduler.lookup(pid);

      assert.strictEqual(process.status, "runnable");
      assert.deepStrictEqual([...parent.links.values()], [pid]);
      assert.deepStrictEqual([...process.links.values()], [parent.pid]);
    });

    it("sends the caller an exit signal when the new process ends", () => {
      Scheduler.current().trapExit = true;

      const pid = spawnLink(erlang, Type.atom("exit"), Type.list([boom]));
      Scheduler.run();

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([Type.atom("EXIT"), pid, boom]),
      ]);
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => spawnLink(integer123, atomA, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => spawnLink(erlang, integer123, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not a list", () => {
      assertBoxedError(
        () => spawnLink(erlang, atomA, integer123),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a list"),
      );
    });

    it("raises ArgumentError if the third argument is not a proper list", () => {
      assertBoxedError(
        () => spawnLink(erlang, atomA, Type.improperList([integer1, integer2])),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError that reports all the invalid arguments", () => {
      assertBoxedError(
        () => spawnLink(integer1, integer2, integer3),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not an atom"],
          [3, "not a list"],
        ]),
      );
    });

    it("error frame carries args and error_info", () => {
      const args = [Type.atom("m"), Type.atom("f"), Type.atom("bad")];
      let caught;

      try {
        spawnLink(...args);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("spawn_link", Type.list(args)),
      ]);
    });

    // Client-only
    it("is in the trace once, above its caller", () => {
      assertPortOnceInTrace(
        "spawn_link",
        [atomA, atomB, atomC],
        "_spawn_with_options",
        5,
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const args of [
        [erlang, atomA, Type.list()],
        [integer1, integer2, integer3],
      ]) {
        assert.throw(
          () => spawnLink(...args),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("spawn_opt/4", () => {
    const spawnOpt = Erlang["spawn_opt/4"];
    const boom = Type.atom("boom");
    const erlang = Type.atom("erlang");
    const isAtom = Type.atom("is_atom");
    const args = Type.list([atomA]);
    const link = Type.atom("link");
    const monitor = Type.atom("monitor");

    const option = (key, value) => Type.tuple([Type.atom(key), value]);

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("with no options spawns the process without a link or a monitor", () => {
      const pid = spawnOpt(erlang, isAtom, args, Type.list());
      const process = Scheduler.lookup(pid);

      assert.isTrue(Type.isPid(pid));
      assert.strictEqual(process.status, "runnable");
      assert.isNull(process.links);
      assert.isNull(process.monitoredBy);
      assert.isNull(Scheduler.current().links);
    });

    it("with link links the new process to the caller before it runs", () => {
      const parent = Scheduler.current();
      const pid = spawnOpt(erlang, isAtom, args, Type.list([link]));
      const process = Scheduler.lookup(pid);

      assert.strictEqual(process.status, "runnable");
      assert.deepStrictEqual([...parent.links.values()], [pid]);
      assert.deepStrictEqual([...process.links.values()], [parent.pid]);
    });

    it("with monitor returns the PID and the monitor's reference, and monitors the new process before it runs", () => {
      const result = spawnOpt(erlang, isAtom, args, Type.list([monitor]));
      const [pid, ref] = Type.tupleToArray(result);
      const process = Scheduler.lookup(pid);

      assert.strictEqual(process.status, "runnable");
      assert.isTrue(Type.isReference(ref));
      assert.strictEqual(process.monitoredBy.size, 1);
      assert.isNull(process.links);

      Scheduler.run();

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([
          Type.atom("DOWN"),
          ref,
          Type.atom("process"),
          pid,
          Type.atom("normal"),
        ]),
      ]);
    });

    it("with link and monitor gives the EXIT before the DOWN", () => {
      Scheduler.current().trapExit = true;

      for (const options of [
        [link, monitor],
        [monitor, link],
        [option("monitor", Type.list()), option("link", Type.list())],
      ]) {
        const result = spawnOpt(
          erlang,
          Type.atom("exit"),
          Type.list([boom]),
          Type.list(options),
        );

        const [pid, ref] = Type.tupleToArray(result);
        Scheduler.run();

        assert.deepStrictEqual(Scheduler.current().mailbox.splice(0), [
          Type.tuple([Type.atom("EXIT"), pid, boom]),
          Type.tuple([Type.atom("DOWN"), ref, Type.atom("process"), pid, boom]),
        ]);
      }
    });

    it("takes each option", () => {
      const maxHeapMap = Type.map([
        [Type.atom("size"), Type.integer(233)],
        [Type.atom("kill"), Type.boolean(true)],
        [Type.atom("error_logger"), Type.boolean(false)],
        [Type.atom("include_shared_binaries"), Type.boolean(true)],
        [Type.atom("other"), integer1],
      ]);

      const optionLists = [
        [option("priority", Type.atom("low"))],
        [option("priority", Type.atom("normal"))],
        [option("priority", Type.atom("high"))],
        [option("priority", Type.atom("max"))],
        [option("min_heap_size", integer0)],
        [option("min_heap_size", Type.integer(1000))],
        [option("min_bin_vheap_size", Type.integer(46422))],
        [option("max_heap_size", integer0)],
        [
          option("min_heap_size", Type.integer(1000)),
          option("max_heap_size", integer0),
        ],
        [option("max_heap_size", Type.integer(2n ** 59n - 1n))],
        [option("max_heap_size", maxHeapMap)],
        [option("fullsweep_after", integer0)],
        [option("fullsweep_after", Type.integer(2n ** 59n - 1n))],
        [option("message_queue_data", Type.atom("off_heap"))],
        [option("message_queue_data", Type.atom("on_heap"))],
        [option("async_dist", Type.boolean(true))],
        [option("async_dist", Type.boolean(false))],
        [option("scheduler", integer0)],
        [option("scheduler", integer1)],
      ];

      for (const options of optionLists) {
        const pid = spawnOpt(erlang, isAtom, args, Type.list(options));
        const process = Scheduler.lookup(pid);

        assert.isTrue(Type.isPid(pid));
        assert.isNull(process.links);
        assert.isNull(process.monitoredBy);
      }
    });

    describe("the new process's flags", () => {
      const maxHeapSize = (size, options = {}) =>
        Type.map([
          [Type.atom("size"), Type.integer(size)],
          ...Object.entries({
            error_logger: true,
            include_shared_binaries: false,
            kill: true,
            ...options,
          }).map(([key, value]) => [Type.atom(key), Type.boolean(value)]),
        ]);

      const defaults = {
        async_dist: Type.boolean(false),
        fullsweep_after: Type.integer(65535),
        max_heap_size: maxHeapSize(0),
        message_queue_data: Type.atom("on_heap"),
        min_bin_vheap_size: Type.integer(46422),
        min_heap_size: Type.integer(233),
        priority: Type.atom("normal"),
        scheduler: integer0,
      };

      // Spawns a process that sets the flag, and returns the old value it got.
      const childFlag = (name, options) => {
        const pid = spawnOpt(
          erlang,
          Type.atom("process_flag"),
          Type.list([Type.atom(name), defaults[name]]),
          Type.list(options),
        );

        const process = Scheduler.lookup(pid);
        Scheduler.run();

        return process.result;
      };

      it("are the options", () => {
        const cases = [
          ["async_dist", Type.boolean(true), Type.boolean(true)],
          ["fullsweep_after", Type.integer(10), Type.integer(10)],
          ["fullsweep_after", Type.integer(70000), Type.integer(4464)],
          ["max_heap_size", Type.integer(5000), maxHeapSize(5000)],
          [
            "max_heap_size",
            Type.map([
              [Type.atom("size"), Type.integer(233)],
              [Type.atom("kill"), Type.boolean(false)],
              [Type.atom("other"), integer1],
            ]),
            maxHeapSize(233, {kill: false}),
          ],
          ["message_queue_data", Type.atom("off_heap"), Type.atom("off_heap")],
          ["min_heap_size", Type.integer(1000), Type.integer(1598)],
          ["priority", Type.atom("max"), Type.atom("max")],
          ["scheduler", integer1, integer1],
        ];

        for (const [name, value, expected] of cases) {
          assert.deepStrictEqual(
            childFlag(name, [option(name, value)]),
            expected,
            name,
          );
        }
      });

      it("keep min_bin_vheap_size only next to some of the other options", () => {
        const minBinVheapSize = option(
          "min_bin_vheap_size",
          Type.integer(46423),
        );

        for (const others of [
          [],
          [link],
          [option("async_dist", Type.boolean(true))],
          [option("message_queue_data", Type.atom("off_heap"))],
        ]) {
          assert.deepStrictEqual(
            childFlag("min_bin_vheap_size", [minBinVheapSize, ...others]),
            Type.integer(46422),
          );
        }

        for (const other of [
          option("fullsweep_after", Type.integer(65535)),
          option("max_heap_size", integer0),
          option("min_heap_size", integer0),
          option("priority", Type.atom("normal")),
          option("scheduler", integer0),
        ]) {
          for (const options of [
            [minBinVheapSize, other],
            [other, minBinVheapSize],
          ]) {
            assert.deepStrictEqual(
              childFlag("min_bin_vheap_size", options),
              Type.integer(75113),
            );
          }
        }
      });

      it("are the last values of repeated options", () => {
        const options = [
          option("max_heap_size", maxHeapSize(5000, {kill: false})),
          option("priority", Type.atom("low")),
          option("max_heap_size", Type.integer(6000)),
          option("priority", Type.atom("high")),
        ];

        assert.deepStrictEqual(
          childFlag("max_heap_size", options),
          maxHeapSize(6000),
        );

        assert.deepStrictEqual(
          childFlag("priority", options),
          Type.atom("high"),
        );
      });

      it("have the defaults without options, whatever the parent's flags are", () => {
        const parentFlags = {
          async_dist: Type.boolean(true),
          fullsweep_after: integer3,
          max_heap_size: Type.integer(9000000),
          message_queue_data: Type.atom("off_heap"),
          min_bin_vheap_size: Type.integer(100000),
          min_heap_size: Type.integer(5000),
          priority: Type.atom("high"),
          scheduler: integer1,
        };

        for (const [name, value] of Object.entries(parentFlags)) {
          Erlang["process_flag/2"](Type.atom(name), value);
        }

        for (const [name, value] of Object.entries(defaults)) {
          assert.deepStrictEqual(childFlag(name, []), value, name);
        }
      });
    });

    it("compares max_heap_size with the last min_heap_size, rounded up to a heap size", () => {
      const min = (size) => option("min_heap_size", Type.integer(size));
      const max = (size) => option("max_heap_size", Type.integer(size));

      for (const options of [
        [min(2000), max(2586)],
        [max(2586), min(2000)],
        [min(5000), max(300), min(0)],
        [min(5000), max(300), max(0)],
      ]) {
        assert.isTrue(
          Type.isPid(spawnOpt(erlang, isAtom, args, Type.list(options))),
        );
      }

      for (const options of [
        [min(2000), max(2000)],
        [min(2000), max(2585)],
        [max(2585), min(2000)],
        [min(234), max(375)],
      ]) {
        assertBoxedError(
          () => spawnOpt(erlang, isAtom, args, Type.list(options)),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid spawn option"),
        );
      }
    });

    // Client-only: the BEAM crashes.
    it("raises ArgumentError for a min size past the largest heap size", () => {
      for (const name of ["min_bin_vheap_size", "min_heap_size"]) {
        assertBoxedError(
          () =>
            spawnOpt(
              erlang,
              isAtom,
              args,
              Type.list([option(name, Type.integer(885767171276248n))]),
            ),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid spawn option"),
        );
      }
    });

    describe("{monitor, Opts} with options", () => {
      const tag = Type.atom("my_tag");

      const monitorWith = (...items) => option("monitor", Type.list(items));

      const spawnMonitored = (...options) =>
        Type.tupleToArray(spawnOpt(erlang, isAtom, args, Type.list(options)));

      const down = (downTag, pid, ref) =>
        Type.tuple([
          downTag,
          ref,
          Type.atom("process"),
          pid,
          Type.atom("normal"),
        ]);

      it("puts the tag in the DOWN message", () => {
        const [pid, ref] = spawnMonitored(monitorWith(option("tag", tag)));

        assert.isNull(Scheduler.lookupAlias(ref));

        Scheduler.run();

        assert.deepStrictEqual(Scheduler.current().mailbox, [
          down(tag, pid, ref),
        ]);
      });

      it("makes an alias of the caller with the monitor's reference", () => {
        for (const [mode, isKept] of [
          ["explicit_unalias", true],
          ["demonitor", false],
          ["reply_demonitor", false],
        ]) {
          Scheduler.reset();

          const [pid, ref] = spawnMonitored(
            monitorWith(option("alias", Type.atom(mode))),
          );

          assert.deepStrictEqual(
            Scheduler.lookupAlias(ref),
            {process: Scheduler.current(), mode, priority: false},
            mode,
          );

          Scheduler.run();

          assert.deepStrictEqual(
            Scheduler.current().mailbox,
            [down(Type.atom("DOWN"), pid, ref)],
            mode,
          );

          assert.strictEqual(Scheduler.lookupAlias(ref) !== null, isKept, mode);
        }
      });

      it("is replaced whole by a later monitor option", () => {
        const alias = option("alias", Type.atom("explicit_unalias"));

        for (const [options, expectedTag, hasAlias] of [
          [[monitorWith(option("tag", tag), alias), monitor], null, false],
          [
            [monitorWith(option("tag", tag), alias), monitorWith()],
            null,
            false,
          ],
          [[monitorWith(alias), monitorWith(option("tag", tag))], tag, false],
          [[monitorWith(option("tag", tag)), monitorWith(alias)], null, true],
          [[monitor, monitorWith(option("tag", tag), alias)], tag, true],
        ]) {
          Scheduler.reset();

          const [pid, ref] = spawnMonitored(...options);

          assert.strictEqual(Scheduler.lookupAlias(ref) !== null, hasAlias);

          Scheduler.run();

          assert.deepStrictEqual(Scheduler.current().mailbox, [
            down(expectedTag ?? Type.atom("DOWN"), pid, ref),
          ]);
        }
      });
    });

    it("takes priority in {link, Opts} and {monitor, Opts}", () => {
      const priority = Type.list([Type.atom("priority")]);
      const options = [option("link", priority), option("monitor", priority)];
      const result = spawnOpt(erlang, isAtom, args, Type.list(options));
      const process = Scheduler.lookup(Type.tupleGet(result, 0));

      assert.strictEqual(process.links.size, 1);
      assert.strictEqual(process.monitoredBy.size, 1);
    });

    it("raises ArgumentError for a bad argument next to valid {link, Opts} and {monitor, Opts}", () => {
      const options = Type.list([
        option("link", Type.list([Type.atom("priority")])),
        option("monitor", Type.list([option("tag", atomA)])),
      ]);

      assertBoxedError(
        () => spawnOpt(integer1, isAtom, args, options),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );

      assert.isNull(Scheduler.lookup(Scheduler.pidFor(1)));
    });

    // Client-only: the BEAM takes up to its number of schedulers.
    it("raises ArgumentError for a scheduler other than 0 and 1", () => {
      assertBoxedError(
        () =>
          spawnOpt(
            erlang,
            isAtom,
            args,
            Type.list([option("scheduler", integer2)]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(4, "invalid spawn option"),
      );
    });

    it("raises ArgumentError if an option is invalid", () => {
      const optionLists = [
        [atomA],
        [Type.atom("reply")],
        [option("reply_tag", atomA)],
        [option("link", atomA)],
        [option("link", Type.list([atomA]))],
        [Type.tuple([link, Type.list(), integer1])],
        [option("monitor", Type.list([atomA]))],
        [option("monitor", Type.list([option("alias", atomA)]))],
        [option("monitor", Type.list([option("alias", Type.atom("reply"))]))],
        [option("monitor", Type.improperList([option("tag", atomA), atomA]))],
        // A bad option counts also when a later one replaces it.
        [option("monitor", Type.list([atomA])), monitor],
        [option("priority", atomA)],
        [option("min_heap_size", Type.integer(-1))],
        [option("min_heap_size", Type.integer(2n ** 59n))],
        [option("min_bin_vheap_size", Type.integer(-1))],
        [option("max_heap_size", Type.integer(-1))],
        [option("max_heap_size", Type.integer(232))],
        [option("max_heap_size", Type.integer(2n ** 59n))],
        [option("max_heap_size", float1)],
        [option("max_heap_size", Type.map())],
        [
          option(
            "max_heap_size",
            Type.map([[Type.atom("kill"), Type.boolean(true)]]),
          ),
        ],
        [
          option(
            "max_heap_size",
            Type.map([
              [Type.atom("size"), integer0],
              [Type.atom("kill"), integer1],
            ]),
          ),
        ],
        [option("max_heap_size", Type.map([[Type.atom("size"), integer5]]))],
        [
          option("min_heap_size", Type.integer(1000)),
          option("max_heap_size", Type.integer(500)),
        ],
        [
          option("max_heap_size", Type.integer(500)),
          option("min_heap_size", Type.integer(1000)),
        ],
        [option("fullsweep_after", Type.integer(-1))],
        [option("message_queue_data", atomA)],
        [option("async_dist", integer1)],
        // Flags that aren't options.
        [option("error_handler", atomA)],
        [option("monitor_nodes", Type.boolean(true))],
        [option("save_calls", integer1)],
        [option("sensitive", Type.boolean(true))],
        [option("trap_exit", Type.boolean(true))],
        [option("scheduler", Type.integer(-1))],
        [option("scheduler", atomA)],
      ];

      for (const options of optionLists) {
        assertBoxedError(
          () => spawnOpt(erlang, isAtom, args, Type.list(options)),
          "ArgumentError",
          buildArgumentErrorMsg(4, "invalid spawn option"),
        );
      }
    });

    it("raises ArgumentError if the fourth argument is not a list", () => {
      assertBoxedError(
        () => spawnOpt(erlang, isAtom, args, link),
        "ArgumentError",
        buildArgumentErrorMsg(4, "not a list"),
      );
    });

    it("raises ArgumentError if the fourth argument is not a proper list", () => {
      assertBoxedError(
        () =>
          spawnOpt(erlang, isAtom, args, Type.improperList([link, monitor])),
        "ArgumentError",
        buildArgumentErrorMsg(4, "not a proper list"),
      );
    });

    it("raises ArgumentError if the first argument is not an atom", () => {
      assertBoxedError(
        () => spawnOpt(integer123, isAtom, args, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    });

    it("raises ArgumentError if the second argument is not an atom", () => {
      assertBoxedError(
        () => spawnOpt(erlang, integer123, args, Type.list()),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an atom"),
      );
    });

    it("raises ArgumentError if the third argument is not a proper list", () => {
      assertBoxedError(
        () =>
          spawnOpt(
            erlang,
            isAtom,
            Type.improperList([integer1, integer2]),
            Type.list(),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(3, "not a proper list"),
      );
    });

    it("raises ArgumentError that reports the invalid arguments and the invalid option", () => {
      assertBoxedError(
        () => spawnOpt(integer1, integer2, integer3, Type.list([atomA])),
        "ArgumentError",
        buildMultiArgumentErrorMsg([
          [1, "not an atom"],
          [2, "not an atom"],
          [3, "not a list"],
          [4, "invalid spawn option"],
        ]),
      );
    });

    it("error frame carries args and error_info, with the badopt cause for an invalid option", () => {
      const badArgs = [Type.atom("m"), Type.atom("f"), atomA, Type.list()];
      const badOptions = [erlang, isAtom, args, Type.list([atomA])];

      for (const [callArgs, cause] of [
        [badArgs, null],
        [badOptions, "badopt"],
      ]) {
        let caught;

        try {
          spawnOpt(...callArgs);
        } catch (e) {
          caught = e;
        }

        assert.deepStrictEqual(caught.stacktrace, [
          ertsErrorFrame("spawn_opt", Type.list(callArgs), cause),
        ]);
      }
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for invalid arguments", () => {
      ERTS.scheduler = null;

      for (const callArgs of [
        [erlang, isAtom, args, Type.list()],
        [integer1, integer2, integer3, atomA],
      ]) {
        assert.throw(
          () => spawnOpt(...callArgs),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("split_binary/2", () => {
    const split_binary = Erlang["split_binary/2"];

    const emptyBitstring = Type.bitstring("");

    it("splits binary at position 0", () => {
      const binary = Type.bitstring("0123456789");
      const position = Type.integer(0);

      const result = split_binary(binary, position);
      const expected = Type.tuple([emptyBitstring, binary]);

      assertBoxedStrictEqual(result, expected);
    });

    it("splits binary at middle position", () => {
      const binary = Type.bitstring("0123456789");
      const position = Type.integer(3);

      const result = split_binary(binary, position);
      const expected = Type.tuple([
        Type.bitstring("012"),
        Type.bitstring("3456789"),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("splits binary at end position", () => {
      const binary = Type.bitstring("0123456789");
      const position = Type.integer(10);

      const result = split_binary(binary, position);
      const expected = Type.tuple([binary, emptyBitstring]);

      assertBoxedStrictEqual(result, expected);
    });

    it("splits empty binary", () => {
      const binary = emptyBitstring;
      const position = Type.integer(0);

      const result = split_binary(binary, position);
      const expected = Type.tuple([emptyBitstring, emptyBitstring]);

      assertBoxedStrictEqual(result, expected);
    });

    it("splits single character binary", () => {
      const binary = Type.bitstring("a");
      const position = Type.integer(1);

      const result = split_binary(binary, position);
      const expected = Type.tuple([binary, emptyBitstring]);

      assertBoxedStrictEqual(result, expected);
    });

    it("splits Unicode binary", () => {
      const binary = Type.bitstring("全息图全息图");
      const position = Type.integer(4);

      const result = split_binary(binary, position);

      const expected = Type.tuple([
        Bitstring.fromBytes([229, 133, 168, 230]),
        Bitstring.fromBytes([
          129, 175, 229, 155, 190, 229, 133, 168, 230, 129, 175, 229, 155, 190,
        ]),
      ]);

      assertBoxedStrictEqual(result, expected);
    });

    it("raises ArgumentError if the first argument is not a binary", () => {
      assertBoxedError(
        () => split_binary(Type.atom("abc"), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the first argument is a non-binary bitstring", () => {
      assertBoxedError(
        () => split_binary(Type.bitstring([1, 0, 1]), Type.integer(1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a binary"),
      );
    });

    it("raises ArgumentError if the second argument is not an integer", () => {
      assertBoxedError(
        () => split_binary(Type.bitstring("abc"), Type.atom("invalid")),
        "ArgumentError",
        buildArgumentErrorMsg(2, "not an integer"),
      );
    });

    it("raises ArgumentError if the second argument is a negative integer", () => {
      assertBoxedError(
        () => split_binary(Type.bitstring("abc"), Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("raises ArgumentError if position is greater than binary size", () => {
      assertBoxedError(
        () => split_binary(Type.bitstring("abc"), Type.integer(4)),
        "ArgumentError",
        buildArgumentErrorMsg(2, "out of range"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["split_binary/2"](Type.atom("a"), Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame(
          "split_binary",
          Type.list([Type.atom("a"), Type.integer(1)]),
        ),
      ]);
    });
  });

  describe("start_timer/3", () => {
    const start_timer = Erlang["start_timer/3"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => start_timer(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );

      assert.strictEqual(clock.countTimers(), 0);
    }

    it("sends a {timeout, ref, message} tuple at the given time, not before", () => {
      const ref = start_timer(Type.integer(100), ERTS.INIT_PID, message);

      assert.isTrue(Type.isReference(ref));
      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(99);
      assert.deepStrictEqual(Scheduler.current().mailbox, []);

      clock.tick(2);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([Type.atom("timeout"), ref, message]),
      ]);
    });

    it("sends to a registered name", () => {
      const name = Type.atom("my_name_to_start_timer_to");
      Scheduler.register(name, Scheduler.current());

      const ref = start_timer(integer10, name, message);
      clock.tick(11);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([Type.atom("timeout"), ref, message]),
      ]);
    });

    it("raises ArgumentError if the time is invalid", () => {
      assertInvalid(
        [Type.integer(-1), ERTS.INIT_PID, message],
        [[1, "out of range"]],
      );
    });

    it("raises ArgumentError if the destination is invalid", () => {
      assertInvalid(
        [integer1, integer5, message],
        [[2, "not a pid or an atom"]],
      );
    });

    it("error frame carries args and error_info with the cause for an invalid time", () => {
      const args = [Type.integer(-1), integer5, atomA];

      assert.deepStrictEqual(
        catchError(() => start_timer(...args)).stacktrace,
        [ertsErrorFrame("start_timer", Type.list(args), "time")],
      );
    });

    it("error frame carries args and error_info without a cause for an invalid destination", () => {
      const args = [integer1, integer5, atomA];

      assert.deepStrictEqual(
        catchError(() => start_timer(...args)).stacktrace,
        [ertsErrorFrame("start_timer", Type.list(args))],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => start_timer(integer1, ERTS.INIT_PID, message),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("start_timer/4", () => {
    const start_timer = Erlang["start_timer/4"];
    const message = Type.tuple([Type.atom("my_message"), integer1]);
    const absolute = Type.keywordList([[Type.atom("abs"), Type.boolean(true)]]);

    let clock;

    beforeEach(() => {
      clock = sinon.useFakeTimers({
        toFake: ["setTimeout", "clearTimeout", "performance"],
      });

      Scheduler.reset();
      ERTS.scheduler = Scheduler;
      clock.tick(1_000);
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
      clock.restore();
    });

    function assertInvalid(args, errors) {
      assertBoxedError(
        () => start_timer(...args),
        "ArgumentError",
        buildMultiArgumentErrorMsg(errors),
      );

      assert.strictEqual(clock.countTimers(), 0);
    }

    it("sends a {timeout, ref, message} tuple after a relative time if there are no options", () => {
      const ref = start_timer(
        Type.integer(100),
        ERTS.INIT_PID,
        message,
        Type.list(),
      );

      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(101);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([Type.atom("timeout"), ref, message]),
      ]);
    });

    it("sends a {timeout, ref, message} tuple at an absolute time with {abs, true}", () => {
      const ref = start_timer(
        Type.integer(1_100),
        ERTS.INIT_PID,
        message,
        absolute,
      );

      assert.strictEqual(Scheduler.readTimer(ref), 100);

      clock.tick(101);

      assert.deepStrictEqual(Scheduler.current().mailbox, [
        Type.tuple([Type.atom("timeout"), ref, message]),
      ]);
    });

    it("raises ArgumentError if the time is invalid", () => {
      assertInvalid(
        [Type.integer(-1), ERTS.INIT_PID, message, Type.list()],
        [[1, "out of range"]],
      );
    });

    it("raises ArgumentError if the destination is invalid", () => {
      assertInvalid(
        [integer1, integer5, message, Type.list()],
        [[2, "not a pid or an atom"]],
      );
    });

    // The BEAM reports the options, the 4th argument, as the 3rd one.
    it("raises ArgumentError if the options are invalid", () => {
      assertInvalid(
        [integer1, ERTS.INIT_PID, message, Type.list([atomA])],
        [[3, "invalid option in list"]],
      );
    });

    it("error frame carries args and error_info with the cause for invalid options", () => {
      const args = [integer1, ERTS.INIT_PID, atomA, Type.list([atomB])];

      assert.deepStrictEqual(
        catchError(() => start_timer(...args)).stacktrace,
        [ertsErrorFrame("start_timer", Type.list(args), "badopt")],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.throw(
        () => start_timer(integer1, ERTS.INIT_PID, message, Type.list()),
        HologramInterpreterError,
        "client processes need pausable execution, which is off",
      );
    });
  });

  describe("system_info/1", () => {
    const system_info = Erlang["system_info/1"];

    it("returns the endian", () => {
      const result = system_info(Type.atom("endian"));

      assert.deepEqual(result, Type.atom("little"));
    });

    it("returns the OS type", () => {
      const result = system_info(Type.atom("os_type"));

      assert.deepEqual(
        result,
        Type.tuple([Type.atom("unix"), Type.atom("web")]),
      );
    });

    it("returns the OS version", () => {
      const result = system_info(Type.atom("os_version"));

      assert.deepEqual(
        result,
        Type.tuple([Type.integer(0), Type.integer(0), Type.integer(0)]),
      );
    });

    it("returns the emulated OTP release", () => {
      const result = system_info(Type.atom("otp_release"));

      assert.deepEqual(result, Type.charlist("29"));
    });

    it("returns the word size", () => {
      const result = system_info(Type.atom("wordsize"));

      assert.deepEqual(result, Type.integer(8));
    });

    it("raises ArgumentError on non-atom item", () => {
      assertBoxedError(
        () => system_info(Type.integer(123)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid system info item"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["system_info/1"](Type.integer(1));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("system_info", Type.list([Type.integer(1)])),
      ]);
    });
  });

  // Simplified tests since JS port delegates to :os.system_time/0
  describe("system_time/0", () => {
    const system_time = Erlang["system_time/0"];

    // Note: Elixir test is named "returns current system time in native time unit (nanoseconds)"
    it("delegates to :os.system_time/0", () => {
      const beforeNs = Erlang_Os["system_time/0"]();
      const result = system_time();
      const afterNs = Erlang_Os["system_time/0"]();

      assert.isTrue(Type.isInteger(result));
      assert.isAtLeast(
        Type.integerToBigInt(result),
        Type.integerToBigInt(beforeNs),
      );
      assert.isAtMost(
        Type.integerToBigInt(result),
        Type.integerToBigInt(afterNs),
      );
    });
  });

  // Simplified tests since JS port delegates to :os.system_time/1
  describe("system_time/1", () => {
    const system_time = Erlang["system_time/1"];

    // Note: Elixir test is named "returns current system time in the given time unit"
    it("delegates to :os.system_time/1", () => {
      const unit = Type.atom("microsecond");
      const beforeUs = Erlang_Os["system_time/1"](unit);
      const result = system_time(unit);
      const afterUs = Erlang_Os["system_time/1"](unit);

      assert.isTrue(Type.isInteger(result));
      assert.isAtLeast(
        Type.integerToBigInt(result),
        Type.integerToBigInt(beforeUs),
      );
      assert.isAtMost(
        Type.integerToBigInt(result),
        Type.integerToBigInt(afterUs),
      );
    });
  });

  describe("term_to_binary/1", () => {
    const binary_to_term = Erlang["binary_to_term/1"];
    const term_to_binary = Erlang["term_to_binary/1"];

    const assertRoundTrip = (term) =>
      assertBoxedStrictEqual(binary_to_term(term_to_binary(term)), term);

    it("integer", () => {
      const result = term_to_binary(integer1);

      assertBoxedStrictEqual(result, Bitstring.fromBytes([131, 97, 1]));
      assertRoundTrip(integer1);
    });

    it("identifiers of this page load", () => {
      const {CLIENT_NODE, clientCreation} = ERTS.nodeTable;

      assertRoundTrip(ERTS.INIT_PID);
      assertRoundTrip(Type.pid(CLIENT_NODE, [1, 2, clientCreation]));
      assertRoundTrip(Type.port(CLIENT_NODE, [5, clientCreation]));
      assertRoundTrip(ERTS.uniqueReference());
    });

    describe("a PID saved by an earlier page load", () => {
      const clientCreation = ERTS.nodeTable.clientCreation;

      beforeEach(() => {
        Scheduler.reset();
        ERTS.scheduler = Scheduler;
      });

      afterEach(() => {
        ERTS.nodeTable.clientCreation = clientCreation;
        Scheduler.reset();
        ERTS.scheduler = null;
      });

      function spawnWaiting() {
        const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
        Scheduler.run();

        return process;
      }

      // Saves the PID the function gives, then plays the next page load, and returns the PID read
      // back.
      function restoreInNextPageLoad(getPid) {
        const binary = term_to_binary(getPid());

        Scheduler.reset();
        ERTS.nodeTable.clientCreation = (clientCreation ^ 1) >>> 0;

        return binary_to_term(binary);
      }

      it("isn't the process that has its number now", () => {
        const oldPid = restoreInNextPageLoad(() => spawnWaiting().pid);
        const process = spawnWaiting();

        assert.strictEqual(oldPid.segments[0], process.pid.segments[0]);
        assertBoxedFalse(Erlang["=:=/2"](oldPid, process.pid));

        assertBoxedTrue(Erlang["exit/2"](oldPid, Type.atom("kill")));
        assert.strictEqual(process.status, "waiting");
        assert.strictEqual(Scheduler.lookup(process.pid), process);

        assert.strictEqual(Erlang["send/2"](oldPid, atomA), atomA);
        assert.deepStrictEqual(process.mailbox, []);
      });

      it("isn't the root process", () => {
        const oldPid = restoreInNextPageLoad(() => Erlang["self/0"]());

        assertBoxedFalse(Erlang["=:=/2"](oldPid, Erlang["self/0"]()));

        assertBoxedTrue(Erlang["exit/2"](oldPid, Type.atom("kill")));

        assert.strictEqual(Erlang["send/2"](oldPid, atomA), atomA);
        assert.deepStrictEqual(Scheduler.current().mailbox, []);
      });
    });

    it("nested data", () => {
      // {:a, [1.0, "abc" | 2], %{b: [1, 2]}}
      const term = Type.tuple([
        atomA,
        Type.improperList([float1, Type.bitstring("abc"), integer2]),
        Type.map([[atomB, list1]]),
      ]);

      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 104, 3, 119, 1, 97, 108, 0, 0, 0, 2, 70, 63, 240, 0, 0, 0, 0, 0, 0,
        109, 0, 0, 0, 3, 97, 98, 99, 97, 2, 116, 0, 0, 0, 1, 119, 1, 98, 107, 0,
        2, 1, 2,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    it("PID of another node", () => {
      const term = Type.pid("a@host", [1, 2, 3]);
      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 88, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0, 0, 2, 0,
        0, 0, 3,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    it("own PID", () => {
      assertRoundTrip(ERTS.INIT_PID);
    });

    it("port of another node, 64-bit id", () => {
      const term = Type.port("a@host", [0xfffffffffffffffen, 1]);
      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 120, 119, 6, 97, 64, 104, 111, 115, 116, 255, 255, 255, 255, 255,
        255, 255, 254, 0, 0, 0, 1,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    it("reference of another node", () => {
      const term = Type.reference("a@host", 1, [1, 2, 3]);
      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 90, 0, 3, 119, 6, 97, 64, 104, 111, 115, 116, 0, 0, 0, 1, 0, 0, 0,
        1, 0, 0, 0, 2, 0, 0, 0, 3,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    it("own reference", () => {
      assertRoundTrip(Erlang["make_ref/0"]());
    });

    it("Elixir function capture", () => {
      const term = Erlang["make_fun/3"](
        Type.alias("Enum"),
        Type.atom("map"),
        integer2,
      );

      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 113, 119, 11, 69, 108, 105, 120, 105, 114, 46, 69, 110, 117, 109,
        119, 3, 109, 97, 112, 97, 2,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    it("Erlang function capture", () => {
      const term = Erlang["make_fun/3"](
        Type.atom("lists"),
        Type.atom("map"),
        integer2,
      );

      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 113, 119, 5, 108, 105, 115, 116, 115, 119, 3, 109, 97, 112, 97, 2,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });

    // binary_to_term/1 doesn't decode local funs on the client yet.
    it("local fun, laid out as fun_info/1 describes it", () => {
      const fun = Type.anonymousFunction(
        1,
        [],
        contextFixture({
          module: "Hologram.Test.Fixtures.ExJsConsistency.Erlang.Module1",
          vars: {x: integer5},
        }),
      );

      const fetchInfo = (item) =>
        Type.tupleGet(Erlang["fun_info/2"](fun, Type.atom(item)), 1);

      const encodeNested = (term) => [
        ...Bitstring.toBytes(term_to_binary(term)).slice(1),
      ];

      const index = Type.integerToNumber(fetchInfo("new_index"));

      const rest = [
        1,
        ...Bitstring.toBytes(fetchInfo("new_uniq")),
        ...[index >>> 24, (index >>> 16) & 255, (index >>> 8) & 255],
        index & 255,
        ...[0, 0, 0, 1],
        ...encodeNested(fetchInfo("module")),
        ...encodeNested(fetchInfo("index")),
        ...encodeNested(fetchInfo("uniq")),
        ...encodeNested(fetchInfo("pid")),
        ...[97, 5],
      ];

      const expected = Bitstring.fromBytes([
        ...[131, 112],
        ...[0, 0, 0, rest.length + 4],
        ...rest,
      ]);

      assertBoxedStrictEqual(term_to_binary(fun), expected);
    });

    it("compiled fun with a new uniq", () => {
      // fun(X) -> {X, A} end in a(A) of the Erlang module u
      const fun = Type.compiledFunction(
        Type.atom("u"),
        "-a/1-fun-0-",
        1,
        3,
        111932525,
        [integer5],
        (...args) => Type.tuple(args),
        Type.bitstring("0123456789abcdef"),
      );

      const pid = [
        ...Bitstring.toBytes(term_to_binary(ERTS.INIT_PID)).slice(1),
      ];

      const rest = [
        1,
        ...new TextEncoder().encode("0123456789abcdef"),
        ...[0, 0, 0, 3],
        ...[0, 0, 0, 1],
        ...[119, 1, 117],
        ...[97, 3],
        ...[98, 6, 171, 244, 109],
        ...pid,
        ...[97, 5],
      ];

      const expected = Bitstring.fromBytes([
        ...[131, 112],
        ...[0, 0, 0, rest.length + 4],
        ...rest,
      ]);

      assertBoxedStrictEqual(term_to_binary(fun), expected);
    });

    it("native record", () => {
      const term = nativeRecordFixture([integer1, integer2], {
        module: "my_mod",
        name: "my_rec",
        isExported: true,
        fieldNames: ["y", "x"],
      });

      const result = term_to_binary(term);

      const expected = Bitstring.fromBytes([
        131, 67, 0, 0, 0, 2, 1, 119, 6, 109, 121, 95, 109, 111, 100, 119, 6,
        109, 121, 95, 114, 101, 99, 119, 1, 121, 119, 1, 120, 97, 1, 97, 2,
      ]);

      assertBoxedStrictEqual(result, expected);
      assertRoundTrip(term);
    });
  });

  describe("term_to_binary/2", () => {
    const binary_to_term = Erlang["binary_to_term/1"];
    const term_to_binary = Erlang["term_to_binary/2"];

    const compressed = Type.atom("compressed");
    const deterministic = Type.atom("deterministic");
    const local = Type.atom("local");

    const option = (name, value) => Type.tuple([Type.atom(name), value]);
    const level = (value) => option("compressed", Type.integer(value));
    const minorVersion = (value) =>
      option("minor_version", Type.integer(value));

    const assertBytes = (term, opts, expected) =>
      assertBoxedStrictEqual(
        term_to_binary(term, Type.list(opts)),
        Bitstring.fromBytes(expected),
      );

    // A list with "hologram" 5 times, 71 bytes without the version byte.
    const compressible = Type.list(
      new Array(5).fill(Type.bitstring("hologram")),
    );

    const uncompressedBytes = Bitstring.toBytes(
      Erlang["term_to_binary/1"](compressible),
    );

    // These are the bytes unmodified zlib gives. For this term the levels differ only in the second
    // byte of the zlib header.
    const compressedBytes = (secondByte) => [
      131,
      80,
      0,
      0,
      0,
      71,
      120,
      secondByte,
      203,
      97,
      96,
      96,
      96,
      205,
      5,
      18,
      28,
      25,
      249,
      57,
      249,
      233,
      69,
      137,
      185,
      228,
      112,
      178,
      0,
      138,
      90,
      19,
      226,
    ];

    it("local, with identifiers of this page load", () => {
      const {CLIENT_NODE, clientCreation} = ERTS.nodeTable;

      const term = Type.list([
        ERTS.INIT_PID,
        Type.pid(CLIENT_NODE, [1, 2, clientCreation]),
        Type.port(CLIENT_NODE, [5, clientCreation]),
        ERTS.uniqueReference(),
      ]);

      const binary = term_to_binary(term, Type.list([local]));

      assertBoxedStrictEqual(binary_to_term(binary), term);
    });

    it("no options", () => {
      assertBytes(integer1, [], [131, 97, 1]);
    });

    describe("compressed", () => {
      it("uses level 6 by default", () => {
        assertBytes(compressible, [compressed], compressedBytes(156));
      });

      it("gives a term that decodes back", () => {
        const result = term_to_binary(compressible, Type.list([compressed]));
        assertBoxedStrictEqual(binary_to_term(result), compressible);
      });

      for (const [value, secondByte] of [
        [1, 1],
        [2, 94],
        [5, 94],
        [6, 156],
        [7, 218],
        [9, 218],
      ]) {
        it(`level ${value}`, () => {
          assertBytes(
            compressible,
            [level(value)],
            compressedBytes(secondByte),
          );
        });
      }

      describe("on a term whose levels 7 and 9 differ", () => {
        // 2000 bytes of "a" and "b" in a fixed pseudo-random order.
        const chars = [];
        let seed = 1;

        for (let i = 0; i < 2000; i++) {
          seed = (seed * 75 + 74) % 65537;
          chars.push(97 + ((seed >> 8) % 2));
        }

        const term = Bitstring.fromBytes(chars);

        // MD5 of the bytes OTP gives for the term at each level.
        const otpMd5s = {
          7: "eca861fa06347a18fedb126b79b71db3",
          9: "5608eff68e3a2ff4dae5ef6694b2e4ee",
        };

        const md5 = (opts) =>
          createHash("md5")
            .update(Bitstring.toBytes(term_to_binary(term, Type.list(opts))))
            .digest("hex");

        it("level 7", () => {
          assert.equal(md5([level(7)]), otpMd5s[7]);
        });

        it("level 9", () => {
          assert.equal(md5([level(9)]), otpMd5s[9]);
        });

        it("the last of two levels wins", () => {
          assert.equal(md5([level(7), level(9)]), otpMd5s[9]);
        });
      });

      it("level 0 doesn't compress", () => {
        assertBytes(compressible, [level(0)], uncompressedBytes);
      });

      it("keeps the uncompressed form when the compressed one would be larger", () => {
        assertBytes(
          Type.bitstring("a".repeat(14)),
          [compressed],
          [131, 109, 0, 0, 0, 14, ...new Array(14).fill(97)],
        );
      });

      it("uses the compressed form when both are equally long", () => {
        assertBytes(
          Type.bitstring("a".repeat(15)),
          [compressed],
          [
            131, 80, 0, 0, 0, 20, 120, 156, 203, 101, 96, 96, 224, 79, 68, 5, 0,
            55, 0, 6, 44,
          ],
        );
      });

      it("keeps a term of a few bytes uncompressed", () => {
        assertBytes(Type.list(), [compressed], [131, 106]);
      });
    });

    describe("minor_version", () => {
      const term = Type.tuple([Type.atom("é"), Type.float(1.5)]);

      it("0", () => {
        const floatText = new TextEncoder().encode(
          "1.50000000000000000000e+00",
        );

        assertBytes(
          term,
          [minorVersion(0)],
          [131, 104, 2, 100, 0, 1, 233, 99, ...floatText, 0, 0, 0, 0, 0],
        );
      });

      it("1", () => {
        assertBytes(
          term,
          [minorVersion(1)],
          [131, 104, 2, 100, 0, 1, 233, 70, 63, 248, 0, 0, 0, 0, 0, 0],
        );
      });

      it("2", () => {
        assertBytes(
          term,
          [minorVersion(2)],
          [131, 104, 2, 119, 2, 195, 169, 70, 63, 248, 0, 0, 0, 0, 0, 0],
        );
      });
    });

    it("deterministic", () => {
      // %{1 => 1, ..., 40 => 40}, its pairs are stored in another order.
      const numbers = Array.from({length: 40}, (_item, index) => index + 1);

      const map = Type.map(
        numbers.map((number) => [Type.integer(number), Type.integer(number)]),
      );

      const pairs = numbers.flatMap((number) => [97, number, 97, number]);

      assertBytes(map, [deterministic], [131, 116, 0, 0, 0, 40, ...pairs]);
    });

    describe("local", () => {
      it("gives the local form, which decodes back", () => {
        const term = Type.tuple([ERTS.INIT_PID, integer1]);
        const result = term_to_binary(term, Type.list([local]));

        assert.equal(Bitstring.toBytes(result)[1], 121);
        assertBoxedStrictEqual(binary_to_term(result), term);
      });

      it("together with compressed, decodes back", () => {
        const term = Type.list([ERTS.INIT_PID, compressible]);
        const result = term_to_binary(term, Type.list([local, compressed]));

        assert.equal(Bitstring.toBytes(result)[1], 80);
        assertBoxedStrictEqual(binary_to_term(result), term);
      });
    });

    describe("repeated options", () => {
      it("the last compression level wins", () => {
        assertBytes(compressible, [level(1), level(9)], compressedBytes(218));
      });

      it("level 0 after compressed", () => {
        assertBytes(compressible, [compressed, level(0)], uncompressedBytes);
      });

      it("compressed after level 0", () => {
        assertBytes(compressible, [level(0), compressed], compressedBytes(156));
      });

      it("the last minor version wins", () => {
        assertBytes(
          Type.atom("é"),
          [minorVersion(2), minorVersion(1)],
          [131, 100, 0, 1, 233],
        );
      });
    });

    describe("error handling", () => {
      const assertBadOptions = (opts, message) =>
        assertBoxedError(
          () => term_to_binary(integer1, opts),
          "ArgumentError",
          buildArgumentErrorMsg(2, message),
        );

      for (const [name, opts] of [
        ["unknown atom", [Type.atom("bad")]],
        ["unknown option in a tuple", [option("bad", integer1)]],
        ["an option that isn't an atom or a tuple", [integer1]],
        ["a tuple of another size", [Type.tuple([compressed])]],
        ["a flag given as a tuple", [option("local", Type.boolean(true))]],
        ["compression level below 0", [level(-1)]],
        ["compression level above 9", [level(10)]],
        ["compression level over 64 bits", [level(2n ** 64n + 1n)]],
        ["float compression level", [option("compressed", float1)]],
        ["minor version below 0", [minorVersion(-1)]],
        ["minor version above 2", [minorVersion(3)]],
        ["float minor version", [option("minor_version", float1)]],
        ["bad option before a valid one", [level(10), compressed]],
        ["deterministic with local", [deterministic, local]],
        ["local with deterministic", [local, deterministic]],
      ]) {
        it(`raises ArgumentError on ${name}`, () => {
          assertBadOptions(Type.list(opts), "invalid option in list");
        });
      }

      it("raises ArgumentError if the options are not a list", () => {
        assertBadOptions(compressed, "not a list");
      });

      it("raises ArgumentError if the options are an improper list", () => {
        assertBadOptions(
          Type.improperList([compressed, local]),
          "not a proper list",
        );
      });

      it("error frame carries args and error_info", () => {
        const opts = Type.list([Type.atom("bad")]);
        let caught;

        try {
          term_to_binary(integer1, opts);
        } catch (e) {
          caught = e;
        }

        assert.deepStrictEqual(caught.stacktrace, [
          ertsErrorFrame("term_to_binary", Type.list([integer1, opts])),
        ]);
      });
    });
  });

  describe("throw/1", () => {
    const throwFun = Erlang["throw/1"];

    it("throws the given value", () => {
      const value = Type.atom("my_value");

      let error;

      try {
        throwFun(value);
      } catch (e) {
        error = e;
      }

      assert.instanceOf(error, HologramBoxedError);
      assert.deepStrictEqual(error.kind, Type.atom("throw"));
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.deepStrictEqual(error.value, value);
    });

    it("leaves out its own frame", () => {
      const callerFrame = buildFrame("my_module", "my_fun");

      const error = raiseWithFrames(() => {
        CallStack.push(callerFrame);
        wrapPort("throw", 1)(Type.atom("my_value"));
      });

      assert.deepStrictEqual(error.stacktrace, [callerFrame]);
    });

    it("leaves a caller that a tail call hid out of the trace", () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);
      const outerFrame = buildFrame("my_module", "my_outer_fun");

      const error = raiseWithFrames(() => {
        CallStack.push(outerFrame);
        CallStack.push(callerFrame);

        wrapPort("throw", 1)(Type.atom("my_value"));
      });

      assert.deepStrictEqual(error.stacktrace, [outerFrame]);
      assert.isTrue(callerFrame.hidden);
    });
  });

  describe("time/0", () => {
    const time = Erlang["time/0"];

    it("returns a 3-tuple", () => {
      const result = time();

      assert.isTrue(Type.isTuple(result));
      assert.equal(Type.tupleSize(result), 3);

      for (const element of Type.tupleToArray(result)) {
        assert.isTrue(Type.isInteger(element));
      }
    });

    it("matches localtime/0", () => {
      const localtime = Erlang["localtime/0"];

      let before, result, after;

      // Repeated when the second changes between the calls
      do {
        before = localtime();
        result = time();
        after = localtime();
      } while (!Interpreter.isStrictlyEqual(before, after));

      assertBoxedStrictEqual(result, Type.tupleGet(before, 1));
    });

    describe("client-only behaviour", () => {
      const withClock = (nanoseconds, timeZone, fun) => {
        const originalSystemTime = Erlang_Os["system_time/0"];
        const originalTimeZone = process.env.TZ;

        try {
          Erlang_Os["system_time/0"] = () => Type.integer(nanoseconds);
          process.env.TZ = timeZone;

          return fun();
        } finally {
          Erlang_Os["system_time/0"] = originalSystemTime;

          if (originalTimeZone === undefined) {
            delete process.env.TZ;
          } else {
            process.env.TZ = originalTimeZone;
          }
        }
      };

      it("returns the local time", () => {
        const result = withClock(
          1_700_000_000_123_456_789n,
          "Europe/Warsaw",
          time,
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(23), Type.integer(13), Type.integer(20)]),
        );
      });

      it("with a half-hour offset", () => {
        const result = withClock(
          1_700_000_000_123_456_789n,
          "Asia/Kolkata",
          time,
        );

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(3), Type.integer(43), Type.integer(20)]),
        );
      });
    });
  });

  describe("time_offset/0", () => {
    const time_offset = Erlang["time_offset/0"];

    it("returns an integer", () => {
      const result = time_offset();

      assert.isTrue(Type.isInteger(result));
    });

    it("returns difference between system time and monotonic time", () => {
      const systemTime = Type.integerToBigInt(Erlang_Os["system_time/0"]());
      const monotonicTime = Type.integerToBigInt(Erlang["monotonic_time/0"]());
      const offset = Type.integerToBigInt(time_offset());

      // The offset should be close to system_time - monotonic_time
      // Allow small timing drift between calls (10 ms = 10_000_000 ns)
      const expected = systemTime - monotonicTime;
      const diff = offset - expected;
      const absDiff = diff < 0n ? -diff : diff;

      assert.isTrue(absDiff < 10_000_000n);
    });
  });

  describe("time_offset/1", () => {
    const time_offset = Erlang["time_offset/1"];

    it("with valid atom unit", () => {
      const result = time_offset(Type.atom("second"));

      assert.isTrue(Type.isInteger(result));
    });

    it("with valid integer unit", () => {
      const result = time_offset(Type.integer(1000n));

      assert.isTrue(Type.isInteger(result));
    });

    it("applies time unit conversion", () => {
      const micro = Type.integerToBigInt(time_offset(Type.atom("microsecond")));
      const nano = Type.integerToBigInt(time_offset(Type.atom("nanosecond")));

      // Use absolute values since time_offset can be negative
      const absMicro = micro >= 0n ? micro : -micro;
      const absNano = nano >= 0n ? nano : -nano;

      // Allow small timing drift between calls
      assert.isTrue(absNano >= absMicro * 999n);
      assert.isTrue(absNano <= absMicro * 1001n + 1000n);
    });

    it("raises ArgumentError when argument is not atom or integer", () => {
      assertBoxedError(
        () => time_offset(Type.float(1.0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when atom argument is not a valid time unit", () => {
      assertBoxedError(
        () => time_offset(Type.atom("invalid")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is 0", () => {
      assertBoxedError(
        () => time_offset(Type.integer(0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("raises ArgumentError when integer argument is negative", () => {
      assertBoxedError(
        () => time_offset(Type.integer(-1)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid time unit"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["time_offset/1"](Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("time_offset", Type.list([Type.atom("bad")])),
      ]);
    });
  });

  describe("timestamp/0", () => {
    const timestamp = Erlang["timestamp/0"];

    it("returns a 3-tuple of non-negative integers", () => {
      const result = timestamp();

      assert.isTrue(Type.isTuple(result));
      assert.equal(Type.tupleSize(result), 3);

      for (const element of Type.tupleToArray(result)) {
        assert.isTrue(Type.isInteger(element));
        assert.isTrue(Type.integerToBigInt(element) >= 0n);
      }
    });

    it("matches the system time", () => {
      const systemTime = Erlang_Os["system_time/1"];
      const second = Type.atom("second");

      const before = Type.integerToBigInt(systemTime(second));
      const result = timestamp();
      const after = Type.integerToBigInt(systemTime(second));

      const [megaSecs, secs] = Type.tupleToArray(result).map(
        Type.integerToBigInt,
      );

      const seconds = megaSecs * 1_000_000n + secs;

      assert.isTrue(seconds >= before && seconds <= after);
    });

    describe("client-only behaviour", () => {
      const withSystemTime = (nanoseconds, fun) => {
        const originalSystemTime = Erlang_Os["system_time/0"];

        try {
          Erlang_Os["system_time/0"] = () => Type.integer(nanoseconds);

          return fun();
        } finally {
          Erlang_Os["system_time/0"] = originalSystemTime;
        }
      };

      it("splits the system time into megaseconds, seconds and microseconds", () => {
        const result = withSystemTime(1_712_345_678_901_234_567n, timestamp);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.integer(1712),
            Type.integer(345678),
            Type.integer(901234),
          ]),
        );
      });

      it("with zero seconds part", () => {
        const result = withSystemTime(1_700_000_000_123_456_789n, timestamp);

        assertBoxedStrictEqual(
          result,
          Type.tuple([
            Type.integer(1700),
            Type.integer(0),
            Type.integer(123456),
          ]),
        );
      });

      it("truncates nanoseconds", () => {
        const result = withSystemTime(999n, timestamp);

        assertBoxedStrictEqual(
          result,
          Type.tuple([Type.integer(0), Type.integer(0), Type.integer(0)]),
        );
      });
    });
  });

  describe("tl/1", () => {
    const tl = Erlang["tl/1"];

    describe("proper list", () => {
      it("1 item", () => {
        const list = Type.list([Type.integer(1)]);
        const result = tl(list);
        const expected = Type.list();

        assert.deepStrictEqual(result, expected);
      });

      it("2 items", () => {
        const list = Type.list([Type.integer(1), Type.integer(2)]);
        const result = tl(list);
        const expected = Type.list([Type.integer(2)]);

        assert.deepStrictEqual(result, expected);
      });

      it("3 items", () => {
        const list = Type.list([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
        ]);

        const result = tl(list);
        const expected = Type.list([Type.integer(2), Type.integer(3)]);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("improper list", () => {
      it("2 items", () => {
        const list = Type.improperList([Type.integer(1), Type.integer(2)]);
        const result = tl(list);
        const expected = Type.integer(2);

        assert.deepStrictEqual(result, expected);
      });

      it("3 items", () => {
        const list = Type.improperList([
          Type.integer(1),
          Type.integer(2),
          Type.integer(3),
        ]);

        const result = tl(list);
        const expected = Type.improperList([Type.integer(2), Type.integer(3)]);

        assert.deepStrictEqual(result, expected);
      });
    });

    describe("errors", () => {
      it("raises ArgumentError if the argument is an empty boxed list", () => {
        assertBoxedError(
          () => tl(Type.list()),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a nonempty list"),
        );
      });

      it("raises ArgumentError if the argument is not a boxed list", () => {
        assertBoxedError(
          () => tl(Type.integer(123)),
          "ArgumentError",
          buildArgumentErrorMsg(1, "not a nonempty list"),
        );
      });
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["tl/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("tl", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("trunc/1", () => {
    const testedFun = Erlang["trunc/1"];

    it("drops fractional part of positive float", () => {
      const result = testedFun(Type.float(1.23));

      assert.deepStrictEqual(result, integer1);
    });

    it("drops fractional part of negative float", () => {
      const result = testedFun(Type.float(-1.23));
      const expected = Type.integer(-1);

      assert.deepStrictEqual(result, expected);
    });

    it("drops fractional part of negative zero float", () => {
      const result = testedFun(Type.float(-0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("drops fractional part of positive zero float", () => {
      const result = testedFun(Type.float(+0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("drops fractional part of unsigned zero float", () => {
      const result = testedFun(Type.float(0.0));

      assert.deepStrictEqual(result, integer0);
    });

    it("keeps positive integer unchanged", () => {
      const result = testedFun(integer1);

      assert.deepStrictEqual(result, integer1);
    });

    it("keeps negative integer unchanged", () => {
      const integer = Type.integer(-1);
      const result = testedFun(integer);

      assert.deepStrictEqual(result, integer);
    });

    it("keeps zero integer unchanged", () => {
      const result = testedFun(integer0);

      assert.deepStrictEqual(result, integer0);
    });

    it("demonstrates floating-point precision limits for large numbers", () => {
      // eslint-disable-next-line no-loss-of-precision
      const result = testedFun(Type.float(36_028_797_018_963_969.0));

      const expected = Type.integer(36_028_797_018_963_968n);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a number", () => {
      assertBoxedError(
        () => testedFun(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a number"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["trunc/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("trunc", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("tuple_size/1", () => {
    const tuple_size = Erlang["tuple_size/1"];

    it("returns the number of elements in the tuple", () => {
      const tuple = Type.tuple([
        Type.integer(1),
        Type.integer(2),
        Type.integer(3),
      ]);

      assert.deepStrictEqual(tuple_size(tuple), Type.integer(3));
    });

    it("returns 0 for an empty tuple", () => {
      assert.deepStrictEqual(tuple_size(Type.tuple()), Type.integer(0));
    });

    it("raises ArgumentError if the argument is not a tuple", () => {
      assertBoxedError(
        () => tuple_size(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a tuple"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["tuple_size/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("tuple_size", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("tuple_to_list/1", () => {
    const tuple_to_list = Erlang["tuple_to_list/1"];

    it("returns a list corresponding to the given tuple", () => {
      const data = [Type.integer(1), Type.integer(2), Type.integer(3)];
      const tuple = Type.tuple(data);

      const result = tuple_to_list(tuple);
      const expected = Type.list(data);

      assert.deepStrictEqual(result, expected);
    });

    it("raises ArgumentError if the argument is not a tuple", () => {
      assertBoxedError(
        () => tuple_to_list(Type.atom("abc")),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a tuple"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["tuple_to_list/1"](Type.atom("abc"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("tuple_to_list", Type.list([Type.atom("abc")])),
      ]);
    });
  });

  describe("unalias/1", () => {
    const alias = Erlang["alias/1"];
    const send = Erlang["send/2"];
    const unalias = Erlang["unalias/1"];

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("takes the alias away, so messages to it are dropped", () => {
      const ref = alias(Type.list());
      send(ref, integer1);

      assertBoxedTrue(unalias(ref));

      send(ref, integer2);

      assert.deepStrictEqual(Scheduler.current().mailbox, [integer1]);
    });

    it("returns false for an alias that is gone", () => {
      const ref = alias(Type.list());
      unalias(ref);

      const replyRef = alias(Type.list([Type.atom("reply")]));
      send(replyRef, integer1);

      assertBoxedFalse(unalias(ref));
      assertBoxedFalse(unalias(replyRef));
    });

    it("returns false for an alias of another process, which stays", () => {
      let ref = null;

      const process = Scheduler.spawn(() => {
        ref = alias(Type.list());
        return Scheduler.pause(() => null);
      }, []);
      Scheduler.run();

      assertBoxedFalse(unalias(ref));

      send(ref, integer1);

      assert.deepStrictEqual(process.mailbox, [integer1]);
    });

    it("returns false for a reference of no alias, also of another node", () => {
      assertBoxedFalse(unalias(Erlang["make_ref/0"]()));
      assertBoxedFalse(unalias(Type.reference("a@host", 1, [3, 2, 1])));
    });

    it("raises ArgumentError if the argument is not a reference", () => {
      assertBoxedError(
        () => unalias(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a reference"),
      );
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => unalias(atomA)).stacktrace, [
        ertsErrorFrame("unalias", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [Erlang["make_ref/0"](), atomA]) {
        assert.throw(
          () => unalias(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("unique_integer/0", () => {
    const unique_integer = Erlang["unique_integer/0"];

    it("returns a unique integer each time it is called", () => {
      const integer1 = unique_integer();
      assert.isTrue(Type.isInteger(integer1));

      const integer2 = unique_integer();
      assert.isTrue(Type.isInteger(integer2));

      assert.isFalse(Interpreter.isEqual(integer1, integer2));
    });
  });

  // Simplified: always returns monotonic, positive integers regardless of modifiers.
  describe("unique_integer/1", () => {
    const unique_integer = Erlang["unique_integer/1"];

    it("returns a unique integer each time it is called with empty modifier list", () => {
      const integer1 = unique_integer(Type.list());
      assert.isTrue(Type.isInteger(integer1));

      const integer2 = unique_integer(Type.list());
      assert.isTrue(Type.isInteger(integer2));

      assert.isFalse(Interpreter.isEqual(integer1, integer2));
    });

    it("returns a unique integer with positive modifier", () => {
      const integer1 = unique_integer(Type.list([Type.atom("positive")]));
      assert.isTrue(Type.isInteger(integer1));

      const integer2 = unique_integer(Type.list([Type.atom("positive")]));
      assert.isTrue(Type.isInteger(integer2));

      assert.isFalse(Interpreter.isEqual(integer1, integer2));
    });

    it("returns a unique integer with monotonic modifier", () => {
      const integer1 = unique_integer(Type.list([Type.atom("monotonic")]));
      assert.isTrue(Type.isInteger(integer1));

      const integer2 = unique_integer(Type.list([Type.atom("monotonic")]));
      assert.isTrue(Type.isInteger(integer2));

      assert.isFalse(Interpreter.isEqual(integer1, integer2));
    });

    it("returns a unique integer with both positive and monotonic modifiers", () => {
      const integer1 = unique_integer(
        Type.list([Type.atom("positive"), Type.atom("monotonic")]),
      );

      assert.isTrue(Type.isInteger(integer1));

      const integer2 = unique_integer(
        Type.list([Type.atom("positive"), Type.atom("monotonic")]),
      );

      assert.isTrue(Type.isInteger(integer2));

      assert.isFalse(Interpreter.isEqual(integer1, integer2));
    });

    it("raises ArgumentError if the argument is not a list", () => {
      assertBoxedError(
        () => unique_integer(atomAbc),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a list"),
      );
    });

    it("raises ArgumentError if the argument is not a proper list", () => {
      assertBoxedError(
        () =>
          unique_integer(Type.improperList([Type.atom("positive"), atomAbc])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a proper list"),
      );
    });

    it("raises ArgumentError if the modifier is not an atom", () => {
      assertBoxedError(
        () => unique_integer(Type.list([Type.integer(123)])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid modifier"),
      );
    });

    it("raises ArgumentError if the modifier is not a valid modifier", () => {
      assertBoxedError(
        () => unique_integer(Type.list([Type.atom("invalid")])),
        "ArgumentError",
        buildArgumentErrorMsg(1, "invalid modifier"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["unique_integer/1"](Type.atom("bad"));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("unique_integer", Type.list([Type.atom("bad")])),
      ]);
    });
  });

  describe("universaltime/0", () => {
    const universaltime = Erlang["universaltime/0"];

    it("returns a datetime tuple", () => {
      const result = universaltime();

      assert.isTrue(Type.isTuple(result));
      assert.equal(Type.tupleSize(result), 2);

      for (const part of Type.tupleToArray(result)) {
        assert.isTrue(Type.isTuple(part));
        assert.equal(Type.tupleSize(part), 3);

        for (const element of Type.tupleToArray(part)) {
          assert.isTrue(Type.isInteger(element));
        }
      }
    });

    it("matches the system time", () => {
      const systemTime = Erlang_Os["system_time/1"];
      const second = Type.atom("second");

      const before = Type.integerToBigInt(systemTime(second));
      const result = universaltime();
      const after = Type.integerToBigInt(systemTime(second));

      const seconds = Type.integerToBigInt(
        Erlang["universaltime_to_posixtime/1"](result),
      );

      assert.isTrue(seconds >= before && seconds <= after);
    });

    describe("client-only behaviour", () => {
      const withSystemTime = (nanoseconds, fun) => {
        const originalSystemTime = Erlang_Os["system_time/0"];

        try {
          Erlang_Os["system_time/0"] = () => Type.integer(nanoseconds);

          return fun();
        } finally {
          Erlang_Os["system_time/0"] = originalSystemTime;
        }
      };

      const datetime = (year, month, day, hour, minute, second) =>
        Type.tuple([
          Type.tuple([
            Type.integer(year),
            Type.integer(month),
            Type.integer(day),
          ]),
          Type.tuple([
            Type.integer(hour),
            Type.integer(minute),
            Type.integer(second),
          ]),
        ]);

      it("converts the system time to a UTC datetime", () => {
        const result = withSystemTime(
          1_700_000_000_123_456_789n,
          universaltime,
        );

        assertBoxedStrictEqual(result, datetime(2023, 11, 14, 22, 13, 20));
      });

      it("truncates the fraction of a second", () => {
        const result = withSystemTime(
          1_700_000_000_999_999_999n,
          universaltime,
        );

        assertBoxedStrictEqual(result, datetime(2023, 11, 14, 22, 13, 20));
      });

      it("at the epoch", () => {
        const result = withSystemTime(0n, universaltime);

        assertBoxedStrictEqual(result, datetime(1970, 1, 1, 0, 0, 0));
      });
    });
  });

  describe("universaltime_to_localtime/1", () => {
    const universaltime_to_localtime = Erlang["universaltime_to_localtime/1"];

    const datetime = (year, month, day, hour, minute, second) =>
      Type.tuple([
        Type.tuple([
          Type.integer(year),
          Type.integer(month),
          Type.integer(day),
        ]),
        Type.tuple([
          Type.integer(hour),
          Type.integer(minute),
          Type.integer(second),
        ]),
      ]);

    it("raises ArgumentError if the year is below 1902", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(1901, 12, 31, 23, 59, 59)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the year is above 2147483646", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2147483647, 1, 1, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the month is out of range", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2023, 13, 1, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the day doesn't exist", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2023, 2, 29, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the hour is 24", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2023, 1, 1, 24, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the minute is 60", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2023, 1, 1, 0, 60, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the second is 60", () => {
      assertBoxedError(
        () => universaltime_to_localtime(datetime(2023, 1, 1, 0, 0, 60)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the argument is not a tuple", () => {
      assertBoxedError(
        () => universaltime_to_localtime(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the argument has the wrong shape", () => {
      assertBoxedError(
        () =>
          universaltime_to_localtime(
            Type.tuple([Type.tuple([Type.integer(2023), integer1, integer1])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the date has the wrong shape", () => {
      assertBoxedError(
        () =>
          universaltime_to_localtime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1]),
              Type.tuple([integer0, integer0, integer0]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the time has the wrong shape", () => {
      assertBoxedError(
        () =>
          universaltime_to_localtime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1, integer1]),
              Type.tuple([integer0, integer0]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if an element is not an integer", () => {
      assertBoxedError(
        () =>
          universaltime_to_localtime(
            Type.tuple([
              Type.tuple([Type.integer(2023), integer1, integer1]),
              Type.tuple([integer0, integer0, float1]),
            ]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["universaltime_to_localtime/1"](atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("universaltime_to_localtime", Type.list([atomA])),
      ]);
    });

    describe("client-only behaviour", () => {
      const withTimeZone = (timeZone, fun) => {
        const originalTimeZone = process.env.TZ;

        try {
          process.env.TZ = timeZone;

          return fun();
        } finally {
          if (originalTimeZone === undefined) {
            delete process.env.TZ;
          } else {
            process.env.TZ = originalTimeZone;
          }
        }
      };

      it("Europe/Warsaw in summer", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(2026, 7, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 14, 0, 0));
      });

      it("Europe/Warsaw in winter", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(2026, 1, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 13, 0, 0));
      });

      it("local mean time", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(1910, 7, 1, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(1910, 7, 1, 13, 24, 0));
      });

      it("America/New_York in summer", () => {
        const result = withTimeZone("America/New_York", () =>
          universaltime_to_localtime(datetime(2026, 7, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 8, 0, 0));
      });

      it("America/New_York in winter", () => {
        const result = withTimeZone("America/New_York", () =>
          universaltime_to_localtime(datetime(2026, 1, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 7, 0, 0));
      });

      it("Australia/Sydney in summer", () => {
        const result = withTimeZone("Australia/Sydney", () =>
          universaltime_to_localtime(datetime(2026, 1, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 1, 15, 23, 0, 0));
      });

      it("Australia/Sydney in winter", () => {
        const result = withTimeZone("Australia/Sydney", () =>
          universaltime_to_localtime(datetime(2026, 7, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 22, 0, 0));
      });

      it("half-hour offset", () => {
        const result = withTimeZone("Asia/Kolkata", () =>
          universaltime_to_localtime(datetime(2026, 7, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 17, 30, 0));
      });

      it("UTC", () => {
        const result = withTimeZone("UTC", () =>
          universaltime_to_localtime(datetime(2026, 7, 15, 12, 34, 56)),
        );

        assertBoxedStrictEqual(result, datetime(2026, 7, 15, 12, 34, 56));
      });

      it("local date in the next year", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(2026, 12, 31, 23, 30, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2027, 1, 1, 0, 30, 0));
      });

      it("local date in the previous year", () => {
        const result = withTimeZone("America/New_York", () =>
          universaltime_to_localtime(datetime(2026, 1, 1, 2, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2025, 12, 31, 21, 0, 0));
      });

      it("leap day", () => {
        const result = withTimeZone("UTC", () =>
          universaltime_to_localtime(datetime(2024, 2, 29, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2024, 2, 29, 12, 0, 0));
      });

      it("lowest year", () => {
        const result = withTimeZone("UTC", () =>
          universaltime_to_localtime(datetime(1902, 1, 1, 0, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(1902, 1, 1, 0, 0, 0));
      });

      it("highest year", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(2147483646, 7, 15, 12, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(2147483646, 7, 15, 14, 0, 0));
      });

      it("highest datetime", () => {
        const result = withTimeZone("UTC", () =>
          universaltime_to_localtime(datetime(2147483646, 12, 31, 23, 59, 59)),
        );

        assertBoxedStrictEqual(
          result,
          datetime(2147483646, 12, 31, 23, 59, 59),
        );
      });

      it("last year without the year shift", () => {
        const result = withTimeZone("Europe/Warsaw", () =>
          universaltime_to_localtime(datetime(9999, 12, 31, 23, 30, 0)),
        );

        assertBoxedStrictEqual(result, datetime(10000, 1, 1, 0, 30, 0));
      });

      it("first year with the year shift", () => {
        const result = withTimeZone("America/New_York", () =>
          universaltime_to_localtime(datetime(10000, 1, 1, 2, 0, 0)),
        );

        assertBoxedStrictEqual(result, datetime(9999, 12, 31, 21, 0, 0));
      });
    });
  });

  describe("universaltime_to_posixtime/1", () => {
    const universaltime_to_posixtime = Erlang["universaltime_to_posixtime/1"];

    const datetime = (year, month, day, hour, minute, second) =>
      Type.tuple([
        Type.tuple([
          Type.integer(year),
          Type.integer(month),
          Type.integer(day),
        ]),
        Type.tuple([
          Type.integer(hour),
          Type.integer(minute),
          Type.integer(second),
        ]),
      ]);

    it("epoch", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(1970, 1, 1, 0, 0, 0)),
        Type.integer(0),
      );
    });

    it("datetime after the epoch", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(2023, 11, 14, 22, 13, 20)),
        Type.integer(1700000000),
      );
    });

    it("datetime before the epoch", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(1969, 12, 31, 23, 59, 59)),
        Type.integer(-1),
      );
    });

    it("lowest datetime", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(1600, 1, 1, 0, 0, 0)),
        Type.integer(-11676096000),
      );
    });

    it("highest datetime", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(2147483646, 12, 31, 23, 59, 59)),
        Type.integer(67767976201996799n),
      );
    });

    it("leap day", () => {
      assert.deepStrictEqual(
        universaltime_to_posixtime(datetime(2024, 2, 29, 0, 0, 0)),
        Type.integer(1709164800),
      );
    });

    it("raises ArgumentError if the year is below 1600", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(1599, 12, 31, 23, 59, 59)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the year is negative", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(-1, 12, 31, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the year is above 2147483646", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(2147483647, 1, 1, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the month is out of range", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(2023, 13, 1, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the day doesn't exist", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(1900, 2, 29, 0, 0, 0)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the second is 60", () => {
      assertBoxedError(
        () => universaltime_to_posixtime(datetime(2023, 1, 1, 0, 0, 60)),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if the argument has the wrong shape", () => {
      assertBoxedError(
        () =>
          universaltime_to_posixtime(
            Type.tuple([Type.tuple([Type.integer(2023), integer1, integer1])]),
          ),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("raises ArgumentError if an element is not an integer", () => {
      const term = Type.tuple([
        Type.tuple([Type.integer(2023), integer1, integer1]),
        Type.tuple([integer0, integer0, float1]),
      ]);

      assertBoxedError(
        () => universaltime_to_posixtime(term),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a valid universal time"),
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["universaltime_to_posixtime/1"](atomA);
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("universaltime_to_posixtime", Type.list([atomA])),
      ]);
    });
  });

  describe("unlink/1", () => {
    const link = Erlang["link/1"];
    const unlink = Erlang["unlink/1"];

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("takes the link away from both ends", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.run();
      const caller = Scheduler.current();

      link(process.pid);

      assertBoxedTrue(unlink(process.pid));
      assert.strictEqual(caller.links.size, 0);
      assert.strictEqual(process.links.size, 0);
    });

    it("returns true for a process it isn't linked to, itself, a process that has ended, a process of another node and a port, also of the client's node from another creation", () => {
      const waiting = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      const ended = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.run();

      const args = [
        waiting.pid,
        Erlang["self/0"](),
        ended.pid,
        Type.pid("a@host", [5, 0, 7]),
        closedPort,
        otherCreationPort,
      ];

      for (const arg of args) {
        assertBoxedTrue(unlink(arg));
      }
    });

    it("leaves an EXIT message that is already in the mailbox", () => {
      const caller = Scheduler.current();
      caller.trapExit = true;

      const process = Scheduler.spawn(
        () => Erlang["exit/1"](Type.atom("boom")),
        [],
      );

      link(process.pid);
      Scheduler.run();

      assertBoxedTrue(unlink(process.pid));

      assert.deepStrictEqual(caller.mailbox, [
        Type.tuple([Type.atom("EXIT"), process.pid, Type.atom("boom")]),
      ]);
    });

    it("raises ArgumentError if the argument is not a pid or a port", () => {
      assertBoxedError(
        () => unlink(atomA),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    });

    it("raises ArgumentError if the argument is a port of another node", () => {
      assertBoxedError(
        () => unlink(remotePort),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    });

    it("error frame carries args and error_info", () => {
      assert.deepStrictEqual(catchError(() => unlink(atomA)).stacktrace, [
        ertsErrorFrame("unlink", Type.list([atomA])),
      ]);
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [ERTS.INIT_PID, atomA]) {
        assert.throw(
          () => unlink(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("unregister/1", () => {
    const unregister = Erlang["unregister/1"];
    const whereis = Erlang["whereis/1"];
    const name = Type.atom("my_name_to_unregister");

    function assertNotRegistered(arg) {
      assertBoxedError(
        () => unregister(arg),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not a pid"),
      );
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns true and frees the name", () => {
      Scheduler.register(name, Scheduler.current());

      assertBoxedTrue(unregister(name));
      assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
    });

    it("frees the name of another process", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.register(name, process);

      assertBoxedTrue(unregister(name));
      assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
    });

    it("frees nil as a name", () => {
      Scheduler.register(Type.nil(), Scheduler.current());

      assertBoxedTrue(unregister(Type.nil()));
      assert.deepStrictEqual(whereis(Type.nil()), Type.atom("undefined"));
    });

    it("lets the process get a new name", () => {
      const newName = Type.atom("my_new_name");
      const process = Scheduler.current();

      Scheduler.register(name, process);
      unregister(name);
      Scheduler.register(newName, process);

      assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
      assert.strictEqual(whereis(newName), process.pid);
    });

    it("raises ArgumentError if nobody has the name", () => {
      assertNotRegistered(Type.atom("my_unused_name"));
    });

    it("raises ArgumentError if the name is already unregistered", () => {
      Scheduler.register(name, Scheduler.current());
      unregister(name);

      assertNotRegistered(name);
    });

    it("raises ArgumentError if the process with the name has ended", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.register(name, process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assertNotRegistered(name);
    });

    it("raises ArgumentError if the name is undefined", () => {
      assertNotRegistered(Type.atom("undefined"));
    });

    it("raises ArgumentError if the argument is not an atom", () => {
      assertNotRegistered(integer1);
      assertNotRegistered(ERTS.INIT_PID);
    });

    it("error frame carries args and error_info without a cause", () => {
      assert.deepStrictEqual(
        catchError(() => unregister(integer1)).stacktrace,
        [ertsErrorFrame("unregister", Type.list([integer1]))],
      );
    });

    // Client-only
    it("throws when the build doesn't ship the scheduler, also for an invalid argument", () => {
      ERTS.scheduler = null;

      for (const arg of [name, integer1]) {
        assert.throw(
          () => unregister(arg),
          HologramInterpreterError,
          "client processes need pausable execution, which is off",
        );
      }
    });
  });

  describe("whereis/1", () => {
    const whereis = Erlang["whereis/1"];
    const name = Type.atom("my_name_to_find");

    function assertNotAnAtom(arg) {
      assertBoxedError(
        () => whereis(arg),
        "ArgumentError",
        buildArgumentErrorMsg(1, "not an atom"),
      );
    }

    beforeEach(() => {
      Scheduler.reset();
      ERTS.scheduler = Scheduler;
    });

    afterEach(() => {
      Scheduler.reset();
      ERTS.scheduler = null;
    });

    it("returns the PID of the process itself", () => {
      Scheduler.register(name, Scheduler.current());

      assert.strictEqual(whereis(name), Erlang["self/0"]());
    });

    it("returns the PID of another process", () => {
      const process = Scheduler.spawn(() => Scheduler.pause(() => null), []);
      Scheduler.register(name, process);

      assert.strictEqual(whereis(name), process.pid);
    });

    it("finds a process named nil, true or false", () => {
      for (const specialName of [
        Type.nil(),
        Type.boolean(true),
        Type.boolean(false),
      ]) {
        Scheduler.register(specialName, Scheduler.current());
        assert.strictEqual(whereis(specialName), ERTS.INIT_PID);

        Erlang["unregister/1"](specialName);
      }
    });

    it("returns undefined if nobody has the name", () => {
      assert.deepStrictEqual(
        whereis(Type.atom("my_unused_name")),
        Type.atom("undefined"),
      );
    });

    it("returns undefined for undefined", () => {
      assert.deepStrictEqual(
        whereis(Type.atom("undefined")),
        Type.atom("undefined"),
      );
    });

    it("returns undefined if the process with the name has finished", () => {
      const process = Scheduler.spawn(() => Scheduler.state.stack.pop(), []);
      Scheduler.register(name, process);
      Scheduler.run();

      assert.strictEqual(process.status, "done");
      assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
    });

    it("returns undefined if the process with the name has crashed", () => {
      const consoleStub = sinon.stub(console, "error");

      try {
        const process = Scheduler.spawn(() => {
          throw new Error("my error");
        }, []);

        Scheduler.register(name, process);
        Scheduler.run();

        assert.strictEqual(process.status, "failed");
        assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
      } finally {
        consoleStub.restore();
      }
    });

    it("raises ArgumentError if the argument is not an atom", () => {
      assertNotAnAtom(integer1);
      assertNotAnAtom(ERTS.INIT_PID);
    });

    it("error frame carries args and error_info without a cause", () => {
      assert.deepStrictEqual(catchError(() => whereis(integer1)).stacktrace, [
        ertsErrorFrame("whereis", Type.list([integer1])),
      ]);
    });

    // Client-only
    it("returns undefined when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assert.deepStrictEqual(whereis(name), Type.atom("undefined"));
    });

    // Client-only
    it("raises ArgumentError for a non-atom also when the build doesn't ship the scheduler", () => {
      ERTS.scheduler = null;

      assertNotAnAtom(integer1);
    });
  });

  describe("xor/2", () => {
    const xor = Erlang["xor/2"];

    it("true xor false", () => {
      assertBoxedTrue(xor(Type.boolean(true), Type.boolean(false)));
    });

    it("false xor true", () => {
      assertBoxedTrue(xor(Type.boolean(false), Type.boolean(true)));
    });

    it("true xor true", () => {
      assertBoxedFalse(xor(Type.boolean(true), Type.boolean(true)));
    });

    it("false xor false", () => {
      assertBoxedFalse(xor(Type.boolean(false), Type.boolean(false)));
    });

    it("raises ArgumentError if the first argument is not a boolean", () => {
      assertBoxedError(
        () => xor(atomAbc, Type.boolean(true)),
        "ArgumentError",
        "argument error",
      );
    });

    it("raises ArgumentError if the second argument is not a boolean", () => {
      assertBoxedError(
        () => xor(Type.boolean(true), atomAbc),
        "ArgumentError",
        "argument error",
      );
    });

    it("error frame carries args and error_info", () => {
      let caught;

      try {
        Erlang["xor/2"](Type.integer(1), Type.boolean(true));
      } catch (e) {
        caught = e;
      }

      assert.deepStrictEqual(caught.stacktrace, [
        ertsErrorFrame("xor", Type.list([Type.integer(1), Type.boolean(true)])),
      ]);
    });
  });

  describe("yield/0", () => {
    const yield0 = Erlang["yield/0"];

    it("returns true", () => {
      assertBoxedTrue(yield0());
    });
  });
});
