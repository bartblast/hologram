"use strict";

import {
  assert,
  defineRuntimeGlobals,
  hideFormProperties,
} from "../support/helpers.mjs";

import ScrollEvent from "../../../assets/js/events/scroll_event.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("ScrollEvent", () => {
  it("buildEventParam()", () => {
    const event = {target: {scrollLeft: 12, scrollTop: 34}};
    const result = ScrollEvent.buildEventParam(event);

    assert.deepStrictEqual(
      result,
      Type.map([
        [Type.atom("scroll_left"), Type.float(12)],
        [Type.atom("scroll_top"), Type.float(34)],
      ]),
    );
  });

  it("buildEventParam() for a form whose fields hide its scroll offsets", () => {
    const form = document.createElement("form");
    form.innerHTML = '<input name="scrollLeft"><input name="scrollTop">';
    form.scrollLeft = 12;
    form.scrollTop = 34;
    hideFormProperties(form);

    assert.deepStrictEqual(
      ScrollEvent.buildEventParam({target: form}),
      Type.map([
        [Type.atom("scroll_left"), Type.float(12)],
        [Type.atom("scroll_top"), Type.float(34)],
      ]),
    );
  });

  it("isEventIgnored()", () => {
    assert.isFalse(ScrollEvent.isEventIgnored({}));
  });
});
