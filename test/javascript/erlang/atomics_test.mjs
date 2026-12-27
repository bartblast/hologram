"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Erlang_Atomics from "../../../assets/js/erlang/atomics.mjs";
import Erlang_Erts_Internal from "../../../assets/js/erlang/erts_internal.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import HologramBoxedError from "../../../assets/js/errors/boxed_error.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/atomics_test.exs
// Always update both together.

describe("Erlang_Atomics", () => {
  const add = Erlang_Atomics["add/3"];
  const addGet = Erlang_Atomics["add_get/3"];
  const compareExchange = Erlang_Atomics["compare_exchange/4"];
  const exchange = Erlang_Atomics["exchange/3"];
  const get = Erlang_Atomics["get/2"];
  const info = Erlang_Atomics["info/1"];
  const put = Erlang_Atomics["put/3"];

  const ok = Type.atom("ok");

  const maxSigned = Type.integer(2n ** 63n - 1n);
  const maxUnsigned = Type.integer(2n ** 64n - 1n);
  const minSigned = Type.integer(-(2n ** 63n));
  const one = Type.integer(1);
  const two = Type.integer(2);
  const zero = Type.integer(0);

  const belowMinSigned = Type.integer(-(2n ** 63n) - 1n);
  const minusOne = Type.integer(-1);
  const pastMaxSigned = Type.integer(2n ** 63n);
  const pastMaxUnsigned = Type.integer(2n ** 64n);

  const newArray = (size, opts) =>
    Erlang_Erts_Internal["atomics_new/2"](
      Type.integer(size),
      Type.integer(opts),
    );

  let signed, unsigned;

  beforeEach(() => {
    signed = newArray(3, 1);
    unsigned = newArray(3, 0);
  });

  // Fails unless the function raises badarg, with its own name and args in the top frame.
  const assertBadarg = (functionName, args) => {
    let caught = null;

    try {
      Erlang_Atomics[`${functionName}/${args.length}`](...args);
    } catch (error) {
      caught = error;
    }

    assert.instanceOf(caught, HologramBoxedError);
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.deepStrictEqual(caught.value, Type.atom("badarg"));

    assert.deepStrictEqual(caught.stacktrace[0], {
      module: "atomics",
      function: functionName,
      arityOrArgs: Type.list(args),
      file: null,
      line: null,
      errorInfo: Type.map([
        [Type.atom("module"), Type.atom("erl_erts_errors")],
      ]),
    });
  };

  const buildWrongRefs = () => {
    const countersArray = new BigInt64Array(3);
    countersArray[Symbol.for("hologram.atomic_array")] = "counters";

    return [
      Type.atom("abc"),
      Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [3, 2, 1]),
      ERTS.registerNativeObject(countersArray),
      ERTS.registerNativeObject({}),
    ];
  };

  // The other args are valid.
  const testWrongRefOrIndex = (functionName, otherArgs) => {
    it("raises ArgumentError if the first argument is not a reference of an atomics array", () => {
      for (const ref of buildWrongRefs()) {
        assertBadarg(functionName, [ref, one, ...otherArgs]);
      }
    });

    it("raises ArgumentError if the index is not valid", () => {
      const indexes = [
        zero,
        minusOne,
        Type.integer(4),
        pastMaxUnsigned,
        Type.float(1.0),
        Type.atom("abc"),
      ];

      for (const index of indexes) {
        assertBadarg(functionName, [signed, index, ...otherArgs]);
      }
    });
  };

  const testWrongIncrement = (functionName) => {
    it("raises ArgumentError if the increment is not valid", () => {
      const increments = [
        belowMinSigned,
        pastMaxUnsigned,
        Type.float(1.0),
        Type.atom("abc"),
      ];

      for (const increment of increments) {
        assertBadarg(functionName, [signed, one, increment]);
        assertBadarg(functionName, [unsigned, one, increment]);
      }
    });
  };

  // The callback gets the args for the wrong value.
  const testWrongValue = (functionName, buildArgs) => {
    it("raises ArgumentError if the value doesn't fit in the array", () => {
      const notIntegers = [Type.float(1.0), Type.atom("abc")];

      for (const value of [belowMinSigned, pastMaxSigned, ...notIntegers]) {
        assertBadarg(functionName, buildArgs(signed, value));
      }

      for (const value of [minusOne, pastMaxUnsigned, ...notIntegers]) {
        assertBadarg(functionName, buildArgs(unsigned, value));
      }

      assert.deepStrictEqual(get(signed, one), zero);
      assert.deepStrictEqual(get(unsigned, one), zero);
    });
  };

  describe("add/3", () => {
    it("adds to the atomic at the index only", () => {
      assert.deepStrictEqual(add(signed, two, Type.integer(5)), ok);
      assert.deepStrictEqual(add(signed, two, Type.integer(-7)), ok);

      assert.deepStrictEqual(get(signed, one), zero);
      assert.deepStrictEqual(get(signed, two), Type.integer(-2));
      assert.deepStrictEqual(get(signed, Type.integer(3)), zero);
    });

    it("wraps around past the ends of a signed array", () => {
      put(signed, one, maxSigned);
      add(signed, one, one);
      assert.deepStrictEqual(get(signed, one), minSigned);

      add(signed, one, minusOne);
      assert.deepStrictEqual(get(signed, one), maxSigned);
    });

    it("wraps around past the ends of an unsigned array", () => {
      add(unsigned, one, minusOne);
      assert.deepStrictEqual(get(unsigned, one), maxUnsigned);

      add(unsigned, one, one);
      assert.deepStrictEqual(get(unsigned, one), zero);
    });

    it("takes any signed or unsigned 64-bit increment for both kinds of array", () => {
      add(signed, one, maxUnsigned);
      assert.deepStrictEqual(get(signed, one), minusOne);

      add(unsigned, one, minSigned);
      assert.deepStrictEqual(get(unsigned, one), pastMaxSigned);
    });

    testWrongRefOrIndex("add", [one]);
    testWrongIncrement("add");
  });

  describe("add_get/3", () => {
    it("adds to the atomic and returns the new value", () => {
      assert.deepStrictEqual(
        addGet(signed, two, Type.integer(5)),
        Type.integer(5),
      );

      assert.deepStrictEqual(
        addGet(signed, two, Type.integer(-7)),
        Type.integer(-2),
      );

      assert.deepStrictEqual(get(signed, two), Type.integer(-2));
    });

    it("wraps around past the ends of a signed array", () => {
      put(signed, one, maxSigned);

      assert.deepStrictEqual(addGet(signed, one, one), minSigned);
      assert.deepStrictEqual(addGet(signed, one, minusOne), maxSigned);
    });

    it("wraps around past the ends of an unsigned array", () => {
      assert.deepStrictEqual(addGet(unsigned, one, minusOne), maxUnsigned);
      assert.deepStrictEqual(addGet(unsigned, one, one), zero);
    });

    it("takes any signed or unsigned 64-bit increment for both kinds of array", () => {
      assert.deepStrictEqual(addGet(signed, one, maxUnsigned), minusOne);
      assert.deepStrictEqual(addGet(signed, two, minSigned), minSigned);
      assert.deepStrictEqual(addGet(unsigned, one, maxUnsigned), maxUnsigned);
      assert.deepStrictEqual(addGet(unsigned, two, minSigned), pastMaxSigned);
    });

    testWrongRefOrIndex("add_get", [one]);
    testWrongIncrement("add_get");
  });

  describe("compare_exchange/4", () => {
    it("puts the value and returns ok if the atomic has the expected one", () => {
      assert.deepStrictEqual(compareExchange(signed, one, zero, minSigned), ok);
      assert.deepStrictEqual(get(signed, one), minSigned);

      assert.deepStrictEqual(
        compareExchange(unsigned, one, zero, maxUnsigned),
        ok,
      );

      assert.deepStrictEqual(get(unsigned, one), maxUnsigned);
    });

    it("returns the value of the atomic and keeps it if it isn't the expected one", () => {
      put(signed, one, Type.integer(5));

      assert.deepStrictEqual(
        compareExchange(signed, one, Type.integer(4), Type.integer(6)),
        Type.integer(5),
      );

      assert.deepStrictEqual(get(signed, one), Type.integer(5));
    });

    testWrongRefOrIndex("compare_exchange", [zero, one]);

    describe("expected value", () => {
      testWrongValue("compare_exchange", (ref, value) => [
        ref,
        one,
        value,
        one,
      ]);
    });

    describe("desired value", () => {
      testWrongValue("compare_exchange", (ref, value) => [
        ref,
        one,
        zero,
        value,
      ]);
    });
  });

  describe("exchange/3", () => {
    it("puts the value and returns the old one", () => {
      assert.deepStrictEqual(exchange(signed, one, minSigned), zero);
      assert.deepStrictEqual(exchange(signed, one, maxSigned), minSigned);
      assert.deepStrictEqual(get(signed, one), maxSigned);

      assert.deepStrictEqual(exchange(unsigned, one, maxUnsigned), zero);
      assert.deepStrictEqual(exchange(unsigned, one, one), maxUnsigned);
      assert.deepStrictEqual(get(unsigned, one), one);
    });

    testWrongRefOrIndex("exchange", [one]);
    testWrongValue("exchange", (ref, value) => [ref, one, value]);
  });

  describe("get/2", () => {
    it("returns 0 for each atomic of a new array", () => {
      for (const index of [1, 2, 3]) {
        assert.deepStrictEqual(get(signed, Type.integer(index)), zero);
        assert.deepStrictEqual(get(unsigned, Type.integer(index)), zero);
      }
    });

    testWrongRefOrIndex("get", []);
  });

  describe("info/1", () => {
    const buildInfo = (max, memory, min, size) =>
      Type.map([
        [Type.atom("max"), max],
        [Type.atom("memory"), Type.integer(memory)],
        [Type.atom("min"), min],
        [Type.atom("size"), Type.integer(size)],
      ]);

    it("signed array", () => {
      assert.deepStrictEqual(
        info(newArray(1, 1)),
        buildInfo(maxSigned, 48, minSigned, 1),
      );
    });

    it("unsigned array", () => {
      assert.deepStrictEqual(
        info(newArray(10, 0)),
        buildInfo(maxUnsigned, 120, zero, 10),
      );
    });

    it("raises ArgumentError if the argument is not a reference of an atomics array", () => {
      for (const ref of buildWrongRefs()) {
        assertBadarg("info", [ref]);
      }
    });
  });

  describe("put/3", () => {
    it("puts the lowest and the highest value of the array", () => {
      for (const [ref, value] of [
        [signed, minSigned],
        [signed, maxSigned],
        [unsigned, maxUnsigned],
        [unsigned, zero],
      ]) {
        assert.deepStrictEqual(put(ref, one, value), ok);
        assert.deepStrictEqual(get(ref, one), value);
      }
    });

    it("puts the value at the index only", () => {
      put(signed, Type.integer(3), Type.integer(5));

      assert.deepStrictEqual(get(signed, one), zero);
      assert.deepStrictEqual(get(signed, two), zero);
      assert.deepStrictEqual(get(signed, Type.integer(3)), Type.integer(5));
    });

    testWrongRefOrIndex("put", [one]);
    testWrongValue("put", (ref, value) => [ref, one, value]);
  });
});
