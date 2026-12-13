"use strict";

// Numbers atoms in the order the client first compares them, the way the BEAM
// numbers atoms by when they enter its atom table. A flat persistent map sorts
// its top-level atom keys by these numbers, as OTP 26 and later do.
export default class AtomOrder {
  static #numbers = new Map();

  static number(name) {
    let number = AtomOrder.#numbers.get(name);

    if (number === undefined) {
      number = AtomOrder.#numbers.size;
      AtomOrder.#numbers.set(name, number);
    }

    return number;
  }

  // For tests only: atoms seen before would keep their numbers otherwise.
  static reset() {
    AtomOrder.#numbers.clear();
  }
}
