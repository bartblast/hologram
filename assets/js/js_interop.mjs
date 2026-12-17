"use strict";

import ERTS from "./erts.mjs";
import Type from "./type.mjs";

export default class JsInterop {
  // Converts a JavaScript value to a Hologram boxed type.
  static box(value) {
    if (value === null) {
      return Type.nil();
    }

    switch (typeof value) {
      case "bigint":
        return Type.nativeValueStruct("bigint", Type.integer(value));

      case "boolean":
        return Type.boolean(value);

      case "number":
        if (Number.isInteger(value)) {
          return Type.integer(value);
        }

        if (!Number.isFinite(value)) {
          return $.#boxNonFiniteNumber(value);
        }

        return Type.float(value);

      case "string":
        return Type.bitstring(value);

      case "undefined":
        return Type.nativeValueStruct("undefined", Type.nil());
    }

    if (Array.isArray(value)) {
      return Type.list(value.map($.box));
    }

    if (value instanceof Promise) {
      return ERTS.registerPromise(value);
    }

    const proto = Object.getPrototypeOf(value);

    if (proto === Object.prototype || proto === null) {
      return Type.map(
        Object.entries(value).map(([key, value]) => [
          Type.bitstring(key),
          $.box(value),
        ]),
      );
    }

    return $.#boxOpaqueNativeValue(value);
  }

  // Like box() but uses atom keys for plain objects (matching Elixir action param conventions).
  // Recurses through arrays and nested objects. Delegates to box() for leaf values.
  // A lone surrogate in a key becomes U+FFFD, so the atom is the one binary_to_atom/2 makes from the
  // same text.
  static boxActionParam(value) {
    if (Array.isArray(value)) {
      return Type.list(value.map((item) => $.boxActionParam(item)));
    }

    if (value !== null && typeof value === "object") {
      const proto = Object.getPrototypeOf(value);

      if (proto === Object.prototype || proto === null) {
        return Type.map(
          Object.entries(value).map(([key, value]) => [
            Type.atom(key.toWellFormed()),
            $.boxActionParam(value),
          ]),
        );
      }
    }

    return $.box(value);
  }

  // Float terms can't hold NaN or infinity, so these box as native values
  // that unbox back to the original JS number.
  static #boxNonFiniteNumber(value) {
    let name;

    if (Number.isNaN(value)) {
      name = "nan";
    } else if (value > 0) {
      name = "infinity";
    } else {
      name = "neg_infinity";
    }

    return Type.nativeValueStruct("number", Type.atom(name));
  }

  static #boxOpaqueNativeValue(value) {
    const ref = ERTS.registerNativeObject(value);

    return Type.nativeValueStruct(typeof value, ref);
  }
}

const $ = JsInterop;

const {box, boxActionParam} = JsInterop;
export {box, boxActionParam};
