"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {
  byteAt,
  characterEnd,
  isStandIn,
  isTorn,
  lastPositionWithBytes,
  nextBytePosition,
  previousCharacterStart,
} from "../../../../assets/js/erts/regex/regex_torn_positions.mjs";

defineRuntimeGlobals();

// a: 1 byte at 0, é: 2 bytes at 1, €: 3 bytes at 2, 😀: 4 bytes at 3, ends at 5
const text = "aé€😀";

// The stand-ins of 0xFF at 1 and of 0x80 at 4, after 💀 (D83D DC80) at 2
const standInText = "é\udcff\u{1F480}\udc80a";

// Reads the bytes of a text from its start to its end.
const readBytes = (string) => {
  const bytes = [];

  for (
    let position = 0;
    position < string.length;
    position = nextBytePosition(string, position)
  ) {
    bytes.push(byteAt(string, position));
  }

  return bytes;
};

describe("regex_torn_positions", () => {
  describe("byteAt()", () => {
    it("returns each byte of characters of 1 to 4 bytes", () => {
      assert.deepStrictEqual(readBytes(text), [
        ...new TextEncoder().encode(text),
      ]);
    });

    it("returns the byte that a stand-in stands for", () => {
      assert.equal(byteAt(standInText, 1), 0xff);
      assert.equal(byteAt(standInText, 4), 0x80);
    });

    it("returns each byte around stand-ins", () => {
      assert.deepStrictEqual(
        readBytes(standInText),
        [0xc3, 0xa9, 0xff, 0xf0, 0x9f, 0x92, 0x80, 0x80, 0x61],
      );
    });
  });

  describe("characterEnd()", () => {
    it("returns the position after the character", () => {
      assert.equal(characterEnd(text, 1), 2);
      assert.equal(characterEnd(text, 3), 5);
    });

    it("returns the end of the character that the position is inside of", () => {
      assert.equal(characterEnd(text, 1.25), 2);
      assert.equal(characterEnd(text, 3.75), 5);
    });

    it("takes a stand-in as one character", () => {
      assert.equal(characterEnd(standInText, 1), 2);
      assert.equal(characterEnd(standInText, 4), 5);
    });
  });

  it("isStandIn()", () => {
    assert.isFalse(isStandIn(0xdc7f));
    assert.isTrue(isStandIn(0xdc80));
    assert.isTrue(isStandIn(0xdcff));
    assert.isFalse(isStandIn(0xdd00));

    // Its low half is DC80
    assert.isFalse(isStandIn(0x1f480));

    // Its low 16 bits are DC80
    assert.isFalse(isStandIn(0x1dc80));
  });

  it("isTorn()", () => {
    assert.isFalse(isTorn(2));
    assert.isTrue(isTorn(2.25));
  });

  describe("lastPositionWithBytes()", () => {
    it("returns the start of a character", () => {
      assert.equal(lastPositionWithBytes(text, 4), 3);
      assert.equal(lastPositionWithBytes(text, 10), 0);
    });

    it("returns a position inside a character", () => {
      assert.equal(lastPositionWithBytes(text, 3), 3.25);
      assert.equal(lastPositionWithBytes(text, 5), 2.5);
    });

    it("returns the end of the text for 0 bytes", () => {
      assert.equal(lastPositionWithBytes(text, 0), 5);
    });

    it("returns -1 when the text has fewer bytes", () => {
      assert.equal(lastPositionWithBytes(text, 11), -1);
    });

    it("counts a stand-in as one byte", () => {
      assert.equal(lastPositionWithBytes(standInText, 2), 4);
      assert.equal(lastPositionWithBytes(standInText, 6), 2);
      assert.equal(lastPositionWithBytes(standInText, 7), 1);
      assert.equal(lastPositionWithBytes(standInText, 9), 0);
      assert.equal(lastPositionWithBytes(standInText, 10), -1);
    });
  });

  describe("nextBytePosition()", () => {
    it("goes on by a quarter inside a character", () => {
      assert.equal(nextBytePosition(text, 2), 2.25);
      assert.equal(nextBytePosition(text, 2.25), 2.5);
    });

    it("goes on to the next character after the last byte", () => {
      assert.equal(nextBytePosition(text, 0), 1);
      assert.equal(nextBytePosition(text, 2.5), 3);
      assert.equal(nextBytePosition(text, 3.75), 5);
    });

    it("goes past a stand-in at once", () => {
      assert.equal(nextBytePosition(standInText, 1), 2);
      assert.equal(nextBytePosition(standInText, 4), 5);
    });
  });

  describe("previousCharacterStart()", () => {
    it("returns the start of the character before", () => {
      assert.equal(previousCharacterStart(text, 2), 1);
      assert.equal(previousCharacterStart(text, 5), 3);
    });

    it("returns the start of the character that the position is inside of", () => {
      assert.equal(previousCharacterStart(text, 1.25), 1);
      assert.equal(previousCharacterStart(text, 3.5), 3);
    });

    it("takes a stand-in as one character", () => {
      assert.equal(previousCharacterStart(standInText, 5), 4);
      assert.equal(previousCharacterStart(standInText, 4), 2);
      assert.equal(previousCharacterStart(standInText, 2), 1);
      assert.equal(previousCharacterStart(standInText, 1), 0);
    });
  });
});
