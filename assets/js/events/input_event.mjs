/* eslint-disable hologram/no-term-field-access -- DOM events and elements, not terms */

"use strict";

import Type from "../type.mjs";

export default class InputEvent {
  // The DOM input event is not cancelable, so preventDefault would be a no-op.
  static isDefaultAllowed = true;

  static buildEventParam(event) {
    return Type.map([[Type.atom("value"), Type.bitstring(event.target.value)]]);
  }

  static isEventIgnored(_event) {
    return false;
  }
}
