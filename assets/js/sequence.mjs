"use strict";

/* eslint-disable hologram/no-term-field-access -- value is a plain counter, not a term */

export default class Sequence {
  // Made public to make tests easier
  static value = 0;

  static next() {
    $.value += 1;
    return $.value;
  }

  static reset() {
    $.value = 0;
  }
}

const $ = Sequence;
