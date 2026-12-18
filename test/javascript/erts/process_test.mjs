"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Process from "../../../assets/js/erts/process.mjs";

defineRuntimeGlobals();

describe("Process", () => {
  it("constructor", () => {
    const entry = () => null;
    const args = [1, 2];
    const process = new Process(entry, args);

    assert.deepStrictEqual(process.stack, []);
    assert.strictEqual(process.next, entry);
    assert.deepStrictEqual(process.x, [1, 2]);
    assert.notStrictEqual(process.x, args);
    assert.strictEqual(process.status, "runnable");
    assert.isNull(process.result);
    assert.isNull(process.error);
  });
});
