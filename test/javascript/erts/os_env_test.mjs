"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import OsEnv from "../../../assets/js/erts/os_env.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

const improperList = Type.improperList([Type.integer(65), Type.integer(66)]);

describe("OsEnv", () => {
  beforeEach(() => {
    OsEnv.clear();
  });

  it("clear()", () => {
    OsEnv.put("NAME", "value");
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.equal(OsEnv.data.size, 1);

    OsEnv.clear();
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    assert.equal(OsEnv.data.size, 0);
  });

  describe("checkChars()", () => {
    const check = (term, isName = true) => OsEnv.checkChars(term, isName);

    it("not a list: atom", () => {
      assert.deepStrictEqual(check(Type.atom("a")), {error: "not_list"});
    });

    it("improper list", () => {
      assert.deepStrictEqual(check(improperList), {error: "not_proper_list"});
    });

    it("nested improper list", () => {
      assert.deepStrictEqual(check(Type.list([improperList])), {
        error: "not_proper_list",
      });
    });

    it("improper list checked before the items", () => {
      const term = Type.list([Type.atom("a"), improperList]);
      assert.deepStrictEqual(check(term), {error: "not_proper_list"});
    });

    it("binary inside the list", () => {
      const term = Type.list([Type.charlist("PA"), Type.bitstring("TH")]);
      assert.deepStrictEqual(check(term), {error: "not_charlist"});
    });

    it("non-integer checked before invalid characters", () => {
      const term = Type.list([Type.integer(-1), Type.atom("a")]);
      assert.deepStrictEqual(check(term), {error: "not_charlist"});
    });

    it("float inside the list", () => {
      assert.deepStrictEqual(check(Type.list([Type.float(1.0)])), {
        error: "not_charlist",
      });
    });

    it("negative integer", () => {
      assert.deepStrictEqual(check(Type.list([Type.integer(-1)])), {
        error: "invalid_characters",
      });
    });

    it("surrogate", () => {
      assert.deepStrictEqual(check(Type.list([Type.integer(0xd800)])), {
        error: "invalid_characters",
      });
    });

    it("invalid characters checked before zero", () => {
      const term = Type.list([Type.integer(0), Type.integer(0xd800)]);
      assert.deepStrictEqual(check(term), {error: "invalid_characters"});
    });

    it("zero", () => {
      const term = Type.list([Type.integer(65), Type.integer(0)]);
      assert.deepStrictEqual(check(term), {error: "zero_in_list"});
    });

    it("equals sign in a name", () => {
      assert.deepStrictEqual(check(Type.charlist("A=B"), true), {
        error: "eq_in_list",
      });
    });

    it("zero checked before equals sign", () => {
      const term = Type.list([Type.integer(61), Type.integer(0)]);
      assert.deepStrictEqual(check(term), {error: "zero_in_list"});
    });

    it("equals sign in a value", () => {
      assert.deepStrictEqual(check(Type.charlist("A=B"), false), {
        chars: "A=B",
      });
    });

    it("deep list", () => {
      const term = Type.list([
        Type.charlist("PA"),
        Type.list([Type.charlist("TH")]),
      ]);

      assert.deepStrictEqual(check(term), {chars: "PATH"});
    });

    it("empty list", () => {
      assert.deepStrictEqual(check(Type.list()), {chars: ""});
    });

    it("long list", () => {
      const term = Type.list(new Array(300_000).fill(Type.integer(97)));
      assert.deepStrictEqual(check(term), {chars: "a".repeat(300_000)});
    });
  });

  describe("delete()", () => {
    it("removes the name", () => {
      OsEnv.put("NAME", "value");
      OsEnv.delete("NAME");

      assert.isUndefined(OsEnv.get("NAME"));
    });

    it("missing name", () => {
      OsEnv.delete("NAME");
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      assert.equal(OsEnv.data.size, 0);
    });
  });

  it("entries() sorts the names by code point", () => {
    OsEnv.put("\u{1F600}", "astral");
    OsEnv.put("\uE000", "private use");
    OsEnv.put("B", "b");
    OsEnv.put("A", "a");

    assert.deepStrictEqual(OsEnv.entries(), [
      ["A", "a"],
      ["B", "b"],
      ["\uE000", "private use"],
      ["\u{1F600}", "astral"],
    ]);
  });

  it("only put() and delete() call the change hook, before the change", () => {
    const changes = [];

    OsEnv.changeHook = (name, value) =>
      changes.push([name, value, OsEnv.get(name)]);

    try {
      OsEnv.put("NAME", "a");
      OsEnv.putLocal("NAME", "b");
      OsEnv.delete("NAME");
      OsEnv.putLocal("NAME", "c");
      OsEnv.deleteLocal("NAME");
    } finally {
      OsEnv.changeHook = null;
    }

    assert.isUndefined(OsEnv.get("NAME"));

    assert.deepStrictEqual(changes, [
      ["NAME", "a", undefined],
      ["NAME", null, "b"],
    ]);
  });

  describe("get()", () => {
    it("returns the value put", () => {
      OsEnv.put("NAME", "value");
      assert.equal(OsEnv.get("NAME"), "value");
    });
  });
});
