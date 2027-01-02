"use strict";

import {assert} from "../support/helpers.mjs";

import FocusEvent from "../../../assets/js/events/focus_event.mjs";
import Type from "../../../assets/js/type.mjs";

describe("FocusEvent", () => {
  const event = {};

  it("buildEventParam()", () => {
    assert.deepStrictEqual(FocusEvent.buildEventParam(event), Type.map());
  });

  describe("isEventIgnored()", () => {
    afterEach(() => {
      FocusEvent.isRuntimeFocusChange = false;
    });

    it("a focus change the user made", () => {
      assert.isFalse(FocusEvent.isEventIgnored(event));
    });

    it("a focus change the runtime made", () => {
      FocusEvent.isRuntimeFocusChange = true;

      assert.isTrue(FocusEvent.isEventIgnored(event));
    });
  });
});
