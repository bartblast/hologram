"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {isReadWithUcp} from "../../../../assets/js/erts/regex/regex_ucp_sets.mjs";

defineRuntimeGlobals();

const withUcp = (...ascii) => ({ascii, ucp: true});

describe("isReadWithUcp()", () => {
  it("returns true for shorthands and POSIX classes with ucp", () => {
    assert.isTrue(isReadWithUcp({letter: "w"}, withUcp()));
    assert.isTrue(isReadWithUcp({name: "alpha"}, withUcp()));
  });

  it("returns false without ucp", () => {
    const flags = {ascii: [], ucp: false};

    assert.isFalse(isReadWithUcp({letter: "w"}, flags));
    assert.isFalse(isReadWithUcp({name: "alpha"}, flags));
  });

  ["d", "s", "w"].forEach((letter) => {
    it(`goes by the ASCII letter of \\${letter} only`, () => {
      const own = letter.toUpperCase();
      const others = ["D", "P", "S", "T", "W"].filter((kind) => kind !== own);

      assert.isFalse(isReadWithUcp({letter}, withUcp(own)));
      assert.isTrue(isReadWithUcp({letter}, withUcp(...others)));
    });
  });

  it("goes by P for the POSIX classes", () => {
    assert.isFalse(isReadWithUcp({name: "alpha"}, withUcp("P")));
    assert.isTrue(isReadWithUcp({name: "alpha"}, withUcp("D", "S", "T", "W")));
  });

  ["digit", "xdigit"].forEach((name) => {
    it(`goes by P and T for the ${name} class`, () => {
      assert.isFalse(isReadWithUcp({name}, withUcp("P")));
      assert.isFalse(isReadWithUcp({name}, withUcp("T")));
      assert.isTrue(isReadWithUcp({name}, withUcp("D", "S", "W")));
    });
  });
});
