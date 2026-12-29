"use strict";

// In unicode mode \C takes one UTF-8 byte, so it can stop inside a character.
// A global run can also step into one after an empty match, see
// RegexEngine.matchGlobal(). Such a torn position is the character's JS string
// index plus a quarter per byte: in a 4-byte character at index 5 the bytes
// start at 5, 5.25, 5.5 and 5.75, and the next character is at 7. JS string
// methods drop the fraction without an error, so code that can get a torn
// position reads the subject through these functions.
//
// They also know the stand-ins for bad bytes from
// RegexEngine.textWithStandIns(), the lone surrogates U+DC80 to U+DCFF. Each
// takes one byte.

// Returns the UTF-8 byte at the position.
export function byteAt(text, position) {
  const codePoint = text.codePointAt(position);
  const byteLength = utf8Length(codePoint);
  const byteNumber = (position % 1) * 4;

  // The low byte of a stand-in is the byte it stands for
  if (byteLength === 1) return codePoint & 0xff;

  const bits = codePoint >> (6 * (byteLength - 1 - byteNumber));

  // The first byte starts with as many ones as the character has bytes
  return byteNumber === 0
    ? ((0xf00 >> byteLength) & 0xff) | bits
    : 0x80 | (bits & 0x3f);
}

// Returns the position after the character that the position is in or at.
export function characterEnd(text, position) {
  return Math.floor(position) + (text.codePointAt(position) > 0xffff ? 2 : 1);
}

// Returns whether the code point is a stand-in for a bad byte, U+DC80 to U+DCFF. One
// comparison with a mask, since two made the walk of RegexOffsetMap up to twice as slow
// in V8.
export function isStandIn(codePoint) {
  return (codePoint & 0x1fff80) === 0xdc80;
}

export function isTorn(position) {
  return position % 1 !== 0;
}

// Returns the last position with at least the given number of UTF-8 bytes from it to
// the end of the text, or -1 when the whole text has fewer.
export function lastPositionWithBytes(text, byteCount) {
  let missing = byteCount;
  let position = text.length;

  while (missing > 0) {
    if (position === 0) return -1;

    position = previousCharacterStart(text, position);
    missing -= utf8Length(text.codePointAt(position));
  }

  // The last character read can have more bytes than were missing
  return position - missing / 4;
}

// Returns the position after the byte at the position.
export function nextBytePosition(text, position) {
  const byteNumber = (position % 1) * 4;

  return byteNumber + 1 === utf8Length(text.codePointAt(position))
    ? characterEnd(text, position)
    : position + 0.25;
}

// Returns the start of the character that the position is inside of, or of the
// one before it.
export function previousCharacterStart(text, position) {
  const index = Math.ceil(position) - 1;

  return index > 0 && text.codePointAt(index - 1) > 0xffff ? index - 1 : index;
}

function utf8Length(codePoint) {
  if (codePoint <= 0x7f) return 1;
  if (codePoint <= 0x7ff) return 2;
  if (codePoint > 0xffff) return 4;

  return isStandIn(codePoint) ? 1 : 3;
}
