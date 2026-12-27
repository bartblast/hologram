"use strict";

import {
  assert,
  collectGarbage,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import NativeObjectRegistry from "../../../assets/js/erts/native_object_registry.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const ref1 = Type.reference(
  ERTS.nodeTable.CLIENT_NODE,
  ERTS.nodeTable.clientCreation,
  [3, 2, 1],
);
const ref2 = Type.reference(
  ERTS.nodeTable.CLIENT_NODE,
  ERTS.nodeTable.clientCreation,
  [4, 3, 2],
);

// Each call returns a new ref object, equal to the other ones with the same number.
function buildRef(number) {
  return Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [number, 2, 1]);
}

describe("NativeObjectRegistry", () => {
  beforeEach(() => {
    NativeObjectRegistry.clear();
  });

  it("clear()", () => {
    NativeObjectRegistry.put(ref1, {a: 1});
    NativeObjectRegistry.put(ref2, {b: 2});

    assert.equal(NativeObjectRegistry.size, 2);

    NativeObjectRegistry.clear();

    assert.equal(NativeObjectRegistry.size, 0);
  });

  describe("get()", () => {
    it("returns object when it exists", () => {
      const obj = {a: 1};
      NativeObjectRegistry.put(ref1, obj);

      const result = NativeObjectRegistry.get(ref1);

      assert.strictEqual(result, obj);
    });

    it("returns null when object doesn't exist", () => {
      const result = NativeObjectRegistry.get(ref1);

      assert.isNull(result);
    });

    it("returns the symbol itself", () => {
      const symbol = Symbol("a");
      NativeObjectRegistry.put(ref1, symbol);

      assert.strictEqual(NativeObjectRegistry.get(ref1), symbol);
    });
  });

  // Reading the prototype of a revoked proxy, like instanceof does, throws.
  it("get() and getRef() work for a revoked proxy", () => {
    const {proxy, revoke} = Proxy.revocable(new Date(0), {});
    NativeObjectRegistry.put(ref1, proxy);
    revoke();

    assert.isTrue(NativeObjectRegistry.get(ref1) === proxy);
    assert.isTrue(NativeObjectRegistry.getRef(proxy) === ref1);
  });

  describe("getRef()", () => {
    const values = [
      ["object", {a: 1}],
      ["function", () => 42],
      ["symbol", Symbol("a")],
      ["registered symbol", Symbol.for("a")],
    ];

    for (const [name, value] of values) {
      it(`returns the ref of a registered ${name}`, () => {
        NativeObjectRegistry.put(ref1, value);

        assert.strictEqual(NativeObjectRegistry.getRef(value), ref1);
      });

      it(`returns null for an unregistered ${name}`, () => {
        assert.isNull(NativeObjectRegistry.getRef(value));
      });

      it(`returns null for a ${name} after clear()`, () => {
        NativeObjectRegistry.put(ref1, value);
        NativeObjectRegistry.clear();

        assert.isNull(NativeObjectRegistry.getRef(value));
      });

      it(`returns null for a ${name} whose ref was put again with another object`, () => {
        const otherObject = {b: 2};
        NativeObjectRegistry.put(ref1, value);
        NativeObjectRegistry.put(ref1, otherObject);

        assert.isNull(NativeObjectRegistry.getRef(value));
        assert.strictEqual(NativeObjectRegistry.getRef(otherObject), ref1);
      });
    }
  });

  describe("link()", () => {
    it("keeps the entry of an equal ref", async () => {
      const copy = buildRef(5);

      (() => {
        const ref = buildRef(5);
        NativeObjectRegistry.put(ref, {a: 1});
        NativeObjectRegistry.link(copy, Type.encodeMapKey(copy));
      })();

      await collectGarbage();

      assert.deepStrictEqual(NativeObjectRegistry.get(copy), {a: 1});
    });
  });

  describe("put()", () => {
    it("stores multiple objects with different references", () => {
      const obj1 = {a: 1};
      NativeObjectRegistry.put(ref1, obj1);

      const obj2 = {b: 2};
      NativeObjectRegistry.put(ref2, obj2);

      assert.equal(NativeObjectRegistry.size, 2);

      assert.strictEqual(NativeObjectRegistry.get(ref1), obj1);
      assert.strictEqual(NativeObjectRegistry.get(ref2), obj2);
    });

    it("overwrites existing object for the same reference", () => {
      const obj1 = {a: 1};
      const obj2 = {b: 2};

      NativeObjectRegistry.put(ref1, obj1);
      NativeObjectRegistry.put(ref1, obj2);

      assert.equal(NativeObjectRegistry.size, 1);

      assert.strictEqual(NativeObjectRegistry.get(ref1), obj2);
    });
  });

  describe("garbage collection", () => {
    it("keeps the ref of an object that is held after every ref for it is gone", async () => {
      const obj = {a: 1};

      (() => {
        NativeObjectRegistry.put(buildRef(5), obj);
      })();

      await collectGarbage();

      const ref = NativeObjectRegistry.getRef(obj);

      assert.isTrue(Interpreter.isStrictlyEqual(ref, buildRef(5)));
      assert.strictEqual(NativeObjectRegistry.get(ref), obj);
    });

    for (const [name, value] of [
      ["object", {a: 1}],
      ["registered symbol", Symbol.for("a")],
    ]) {
      it(`keeps the ref of a registered ${name} while only a copy of the ref is held`, async () => {
        const copy = buildRef(5);

        (() => {
          NativeObjectRegistry.put(buildRef(5), value);
          NativeObjectRegistry.link(copy, Type.encodeMapKey(copy));
        })();

        await collectGarbage();

        const ref = NativeObjectRegistry.getRef(value);

        assert.isTrue(Interpreter.isStrictlyEqual(ref, copy));
      });
    }

    it("removes an entry once neither its object nor a ref for it is held", async () => {
      (() => {
        NativeObjectRegistry.put(buildRef(5), {a: 1});
      })();

      assert.equal(NativeObjectRegistry.size, 1);

      await collectGarbage();

      assert.equal(NativeObjectRegistry.size, 0);
    });

    it("removes the entry of an object that points back at its ref", async () => {
      (() => {
        const ref = buildRef(5);
        NativeObjectRegistry.put(ref, {callback: () => ref});
      })();

      await collectGarbage();

      assert.equal(NativeObjectRegistry.size, 0);
    });

    it("removes the entry of a symbol once no ref for it is held", async () => {
      const symbol = Symbol.for("a");

      (() => {
        NativeObjectRegistry.put(buildRef(5), symbol);
      })();

      assert.equal(NativeObjectRegistry.size, 1);

      await collectGarbage();

      assert.equal(NativeObjectRegistry.size, 0);
      assert.isNull(NativeObjectRegistry.getRef(symbol));
    });

    it("doesn't keep a symbol once no ref for it is held", async () => {
      const weakRef = (() => {
        const symbol = Symbol("a");
        NativeObjectRegistry.put(buildRef(5), symbol);

        return new WeakRef(symbol);
      })();

      // The first round collects the entry, whose cleanup lets go of the symbol.
      await collectGarbage();
      await collectGarbage();

      assert.isUndefined(weakRef.deref());
    });

    it("keeps the ref of a symbol that was put again under another ref", async () => {
      const symbol = Symbol.for("a");
      const ref = buildRef(6);

      (() => {
        NativeObjectRegistry.put(buildRef(5), symbol);
      })();

      NativeObjectRegistry.put(ref, symbol);

      // Collects the first entry, whose cleanup runs with the new one under the symbol.
      await collectGarbage();

      assert.equal(NativeObjectRegistry.size, 1);
      assert.strictEqual(NativeObjectRegistry.getRef(symbol), ref);
    });
  });
});
