"use strict";

export default class HologramInterpreterError extends Error {
  // The isUnported option marks the error of a function the client doesn't have, or of a case that its
  // version of the function lacks.
  constructor(message, {isUnported = false} = {}) {
    super(message);
    this.name = "HologramInterpreterError";
    this.isUnported = isUnported;
  }

  // Whether a thrown value is an error with the isUnported mark. JS code can throw anything, and
  // checking the class of some values throws, like for a revoked proxy, which would replace the thrown
  // value.
  static isUnported(value) {
    try {
      return value instanceof HologramInterpreterError && value.isUnported;
    } catch {
      return false;
    }
  }
}
