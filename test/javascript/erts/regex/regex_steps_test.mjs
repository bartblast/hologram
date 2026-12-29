"use strict";

import {
  assert,
  DEEP_NESTING,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import {runSteps} from "../../../../assets/js/erts/regex/regex_steps.mjs";

defineRuntimeGlobals();

function* countDown(count) {
  return count === 0 ? 0 : 1 + (yield countDown(count - 1));
}

describe("runSteps()", () => {
  it("returns the result of a generator that yields nothing", () => {
    assert.equal(runSteps(countDown(0)), 0);
  });

  it("gives the results of nested steps back to the steps that yielded them", () => {
    function* branch(...counts) {
      const results = [];

      for (const count of counts) results.push(yield countDown(count));

      return results;
    }

    function* root() {
      return {left: yield branch(1, 2), right: yield branch(3)};
    }

    assert.deepEqual(runSteps(root()), {left: [1, 2], right: [3]});
  });

  it("raises an error thrown in a nested step and runs nothing after it", () => {
    let isResumed = false;

    function* failing() {
      yield countDown(1);
      throw new Error("my message");
    }

    function* root() {
      yield failing();
      isResumed = true;
    }

    assert.throws(() => runSteps(root()), Error, "my message");
    assert.isFalse(isResumed);
  });

  it("runs steps nested deeper than the JS stack allows", () => {
    assert.equal(runSteps(countDown(DEEP_NESTING)), DEEP_NESTING);
  });
});
