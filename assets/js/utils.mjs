"use strict";

// JSON text that stringifyWellFormed/1 writes as it is (see rawJson/1).
class RawJson {
  constructor(json) {
    this.json = json;
  }
}

export default class Utils {
  // The digits an entity id is written in, in ASCII order, so that ids of one width sort as strings
  // in the order of the numbers they write.
  static #BASE62 =
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";

  // 2^128 - 1 in base62, the largest number 22 of its digits may write that 16 bytes hold.
  static #MAX_ENTITY_ID = "7n42DGM5Tflk9n8mt7Fhc7";

  // What stringifyWellFormed/1 writes in place of -0, and how JSON spells it, quotes included,
  // where it isn't an object key.
  static #NEGATIVE_ZERO_MARKER = "\uD800-0";
  static #NEGATIVE_ZERO_MARKER_JSON_REGEX = /"\\ud800-0"(?!:)/g;

  // What stringifyWellFormed/1 writes in place of the text of rawJson/1, before its index. Only a
  // value is put back, not an object key, which isn't made well-formed and so can spell it.
  static #RAW_JSON_MARKER = "\uD800raw";
  static #RAW_JSON_MARKER_JSON_REGEX = /"\\ud800raw(\d+)"(?!:)/g;

  // An escaped surrogate pair or surrogate in JSON text, one whose backslash isn't itself escaped.
  // A pair is matched whole, so a surrogate matched alone is a lone one.
  static #ESCAPED_SURROGATE_REGEX =
    /(?<=(?:^|[^\\])(?:\\\\)*)(?:\\ud[89ab][0-9a-f]{2}\\ud[c-f][0-9a-f]{2}|\\ud[89a-f][0-9a-f]{2})/gi;

  // The millisecond and counter of the last UUIDv7 bytes uuidv7/0 or entityId/0 were built on.
  static #uuidv7LastMs = -1;
  static #uuidv7Counter = 0;

  static chunkArray(array, chunkSize) {
    const result = [];

    for (let i = 0; i < array.length; i += chunkSize) {
      const chunk = array.slice(i, i + chunkSize);
      result.push(chunk);
    }

    return result;
  }

  // The twin of Hologram.DB.Codec.decode(<<_::128>>, :id): the 16 bytes as the big-endian number
  // they hold, in 22 base62 digits, zero padded.
  static entityIdFromBytes(bytes) {
    let number = 0n;

    for (const byte of bytes) {
      number = (number << 8n) | BigInt(byte);
    }

    let id = "";

    for (let index = 0; index < 22; index++) {
      id = Utils.#BASE62[Number(number % 62n)] + id;
      number /= 62n;
    }

    return id;
  }

  // An entity id the way the server spelled it before ids were short, the lowercase 8-4-4-4-12
  // form of the same number - what a grant id is derived from. The given id is taken to be valid.
  static entityIdToUuid(id) {
    let number = 0n;

    for (const char of id) {
      number = number * 62n + BigInt(Utils.#BASE62.indexOf(char));
    }

    return Utils.#uuidSpelling(number.toString(16).padStart(32, "0"));
  }

  // Each call's id sorts after the one before it, as uuidv7/0's UUIDs do: an entity id is the same
  // UUIDv7 bytes, written in base62 (see entityIdFromBytes/1), whose fixed width and ASCII ordered
  // digits keep the bytes' order. The rows a client creates then keep their order by id.
  static entityId() {
    return Utils.entityIdFromBytes(Utils.#uuidv7Bytes());
  }

  // The twin of the :id check in Hologram.Entity.Validator: 22 base62 digits writing a number 16
  // bytes hold. One spelling per id, since both tiers compare ids as strings.
  static isEntityId(value) {
    return (
      typeof value === "string" &&
      /^[0-9A-Za-z]{22}$/.test(value) &&
      value <= Utils.#MAX_ENTITY_ID
    );
  }

  static concatUint8Arrays(arrays) {
    return arrays.reduce((acc, arr) => {
      const mergedArr = new Uint8Array(acc.length + arr.length);
      mergedArr.set(acc);
      mergedArr.set(arr, acc.length);

      return mergedArr;
    }, new Uint8Array());
  }

  static ordinal(number) {
    const enOrdinalRules = new Intl.PluralRules("en-US", {type: "ordinal"});

    switch (enOrdinalRules.select(number)) {
      case "one":
        return `${number}st`;

      case "two":
        return `${number}nd`;

      case "few":
        return `${number}rd`;

      case "other":
        return `${number}th`;
    }
  }

  // 128 random bits in an entity id's spelling, for an id nobody may guess. Nothing in it is the
  // time, unlike in entityId/0, so it sorts nowhere in particular.
  //
  // Not crypto.randomUUID, which a page served over plain HTTP doesn't have.
  static randomId() {
    return Utils.entityIdFromBytes(crypto.getRandomValues(new Uint8Array(16)));
  }

  static randomUint32() {
    return (Math.random() * 0x100000000) >>> 0;
  }

  // JSON text, like a serialized term, that stringifyWellFormed/1 writes as it is, with no walk of
  // what it nests. Its lone surrogates are written as U+FFFD, as those of a value are, and so are
  // those of its object keys, which the server refuses the body over. So it must come from
  // JSON.stringify, which escapes each of them and nothing that is half of a pair.
  static rawJson(text) {
    return new RawJson(text);
  }

  static async runAsyncTask(task) {
    return new Promise((resolve) => {
      setTimeout(() => {
        task();
        resolve();
      }, 0);
    });
  }

  static shallowCloneArray(arr) {
    return [...arr];
  }

  static stringify(value) {
    return JSON.stringify(value, (_key, item) =>
      typeof item === "bigint" ? item.toString() : item,
    );
  }

  // For a body the server has to parse. JSON escapes a lone surrogate, half of a pair, and the
  // server's parser refuses the whole body for it, so each one goes out as U+FFFD, which is what
  // its bytes already are. Only values are read: a key here is a name from the model.
  // JSON.stringify writes -0 as 0, which the server reads as the integer 0, so -0 goes out as
  // -0.0. The replacer swaps it for a marker string holding a lone surrogate, which JSON writes
  // escaped, and the marker is then put back as -0.0. No user string value can spell it: each one
  // is made well-formed first, and a backslash a user string holds comes out doubled. An object key
  // isn't made well-formed, so a marker followed by a colon is a key and stays. The text of
  // rawJson/1 goes in the same way, after the -0 markers are put back.
  static stringifyWellFormed(value) {
    let hasNegativeZero = false;
    const rawTexts = [];

    let json = JSON.stringify(value, (_key, item) => {
      if (item instanceof RawJson) {
        rawTexts.push(item.json);
        return Utils.#RAW_JSON_MARKER + (rawTexts.length - 1);
      }

      if (typeof item === "bigint") {
        return item.toString();
      }

      if (Object.is(item, -0)) {
        hasNegativeZero = true;
        return Utils.#NEGATIVE_ZERO_MARKER;
      }

      return typeof item === "string" ? item.toWellFormed() : item;
    });

    if (hasNegativeZero) {
      json = json.replace(Utils.#NEGATIVE_ZERO_MARKER_JSON_REGEX, "-0.0");
    }

    if (rawTexts.length > 0) {
      json = json.replace(Utils.#RAW_JSON_MARKER_JSON_REGEX, (_marker, index) =>
        rawTexts[index].replace(Utils.#ESCAPED_SURROGATE_REGEX, (escape) =>
          escape.length === 6 ? "\uFFFD" : escape,
        ),
      );
    }

    return json;
  }

  // Keeps the first of the items the comparator considers equal. The comparator can be
  // any equivalence, so each item is compared with every item kept so far.
  static uniqWith(items, comparator) {
    const result = [];

    for (const item of items) {
      if (!result.some((keptItem) => comparator(item, keptItem))) {
        result.push(item);
      }
    }

    return result;
  }

  // Each call's UUID sorts after the one before it, even within a millisecond: the 12 bits after
  // the version hold a counter that starts at a random value below 2048 each new millisecond and
  // counts up within it, and once it runs out the timestamp moves on to the next millisecond
  // (RFC 9562, section 6.2, method 1). For the ids that aren't entity ids, which entityId/0 makes.
  static uuidv7() {
    const hex = Array.from(Utils.#uuidv7Bytes(), (byte) =>
      byte.toString(16).padStart(2, "0"),
    ).join("");

    return Utils.#uuidSpelling(hex);
  }

  static #uuidSpelling(hex) {
    return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`;
  }

  // One generator for uuidv7/0 and entityId/0, so the two share the millisecond and the counter
  // and each call's bytes sort after the last call's, whichever of the two made them.
  static #uuidv7Bytes() {
    const bytes = new Uint8Array(16);
    crypto.getRandomValues(bytes);

    const now = Date.now();

    if (now > Utils.#uuidv7LastMs) {
      Utils.#uuidv7LastMs = now;
      Utils.#uuidv7Counter = ((bytes[6] & 0x07) << 8) | bytes[7];
    } else if (Utils.#uuidv7Counter < 0xfff) {
      Utils.#uuidv7Counter += 1;
    } else {
      Utils.#uuidv7LastMs += 1;
      Utils.#uuidv7Counter = ((bytes[6] & 0x07) << 8) | bytes[7];
    }

    const unixMs = Utils.#uuidv7LastMs;
    const counter = Utils.#uuidv7Counter;

    bytes[0] = Math.floor(unixMs / 2 ** 40) % 256;
    bytes[1] = Math.floor(unixMs / 2 ** 32) % 256;
    bytes[2] = Math.floor(unixMs / 2 ** 24) % 256;
    bytes[3] = Math.floor(unixMs / 2 ** 16) % 256;
    bytes[4] = Math.floor(unixMs / 2 ** 8) % 256;
    bytes[5] = unixMs % 256;

    // Version 7 in the high nibble, then the counter's 12 bits
    bytes[6] = 0x70 | (counter >> 8);
    bytes[7] = counter & 0xff;

    // Variant 0b10 in the two high bits, keeping 6 random bits
    bytes[8] = 0x80 | (bytes[8] & 0x3f);

    return bytes;
  }
}
