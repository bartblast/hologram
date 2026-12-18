"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Erlang_File from "../../../assets/js/erlang/file.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/erlang/file_test.exs
// Always update both together.

describe("Erlang_File", () => {
  describe("native_name_encoding/0", () => {
    it("returns utf8", () => {
      const result = Erlang_File["native_name_encoding/0"]();
      assert.deepStrictEqual(result, Type.atom("utf8"));
    });
  });

  describe("read_link/1", () => {
    const read_link = Erlang_File["read_link/1"];

    const enoent = Type.tuple([Type.atom("error"), Type.atom("enoent")]);
    const badarg = Type.tuple([Type.atom("error"), Type.atom("badarg")]);

    it("binary path that doesn't exist", () => {
      const result = read_link(Type.bitstring("nonexistent_dir/link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("charlist path that doesn't exist", () => {
      const result = read_link(Type.charlist("nonexistent_dir/link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("atom path that doesn't exist", () => {
      const result = read_link(Type.atom("nonexistent_link"));

      assert.deepStrictEqual(result, enoent);
    });

    it("deep list path that doesn't exist", () => {
      const result = read_link(
        Type.list([
          Type.atom("nonexistent_"),
          Type.list([Type.charlist("li"), Type.atom("nk")]),
        ]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("improper list path with an atom tail", () => {
      const result = read_link(
        Type.improperList([Type.atom("nonexistent_"), Type.atom("link")]),
      );

      assert.deepStrictEqual(result, enoent);
    });

    it("binary path that isn't valid UTF-8", () => {
      const result = read_link(Bitstring.fromBytes([255]));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty binary", () => {
      const result = read_link(Type.bitstring(""));

      assert.deepStrictEqual(result, enoent);
    });

    it("empty list", () => {
      const result = read_link(Type.list());

      assert.deepStrictEqual(result, enoent);
    });

    it("binary with a null character", () => {
      const result = read_link(Type.bitstring("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("charlist with a null character", () => {
      const result = read_link(Type.charlist("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("atom with a null character", () => {
      const result = read_link(Type.atom("a\0b"));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with an integer that isn't a code point", () => {
      const result = read_link(Type.list([Type.integer(0xd800)]));

      assert.deepStrictEqual(result, badarg);
    });

    it("list with a binary", () => {
      const result = read_link(Type.list([Type.bitstring("a")]));

      assert.deepStrictEqual(result, badarg);
    });

    it("improper list with an integer tail", () => {
      const result = read_link(
        Type.improperList([Type.integer(97), Type.integer(98)]),
      );

      assert.deepStrictEqual(result, badarg);
    });

    it("bitstring that isn't a binary", () => {
      const result = read_link(Type.bitstring([1, 0, 1]));

      assert.deepStrictEqual(result, badarg);
    });

    it("term that can't be a path", () => {
      const result = read_link(Type.integer(1));

      assert.deepStrictEqual(result, badarg);
    });
  });
});
