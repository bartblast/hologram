"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

import {
  applyOptionSetting,
  startOptionSettings,
} from "../../../../assets/js/erts/regex/regex_options.mjs";

defineRuntimeGlobals();

const setting = ({reset = false, set = "", unset = ""}) => ({
  type: "optionSetting",
  reset,
  set,
  unset,
});

describe("applyOptionSetting()", () => {
  it("sets and unsets options in a copy of the flags", () => {
    const flags = {ascii: [], caseless: false, dotall: true};
    const result = applyOptionSetting(flags, setting({set: "i", unset: "s"}));

    assert.deepEqual(result, {ascii: [], caseless: true, dotall: false});
    assert.deepEqual(flags, {ascii: [], caseless: false, dotall: true});
  });

  it("keeps everything from ucp with a", () => {
    const {ascii} = applyOptionSetting({ascii: []}, setting({set: "a"}));

    assert.sameMembers(ascii, ["D", "P", "S", "T", "W"]);
  });

  it("keeps the digit classes from ucp too with aP", () => {
    const {ascii} = applyOptionSetting({ascii: []}, setting({set: "aP"}));

    assert.sameMembers(ascii, ["P", "T"]);
  });

  ["D", "S", "T", "W"].forEach((kind) => {
    it(`keeps only its own items from ucp with a${kind}`, () => {
      const {ascii} = applyOptionSetting(
        {ascii: []},
        setting({set: `a${kind}`}),
      );

      assert.deepEqual(ascii, [kind]);
    });
  });

  it("reads several ASCII letters among other ones", () => {
    const result = applyOptionSetting(
      {ascii: [], caseless: false},
      setting({set: "aDiaW"}),
    );

    assert.deepEqual(result, {ascii: ["D", "W"], caseless: true});
  });

  it("adds to the ASCII letters already set", () => {
    const {ascii} = applyOptionSetting({ascii: ["D"]}, setting({set: "aW"}));

    assert.deepEqual(ascii, ["D", "W"]);
  });

  it("turns all the ASCII letters off with an unset a", () => {
    const {ascii} = applyOptionSetting(
      {ascii: ["D", "P", "S", "T", "W"]},
      setting({unset: "a"}),
    );

    assert.deepEqual(ascii, []);
  });

  it("turns only the given ASCII letter off", () => {
    const {ascii} = applyOptionSetting(
      {ascii: ["D", "P", "S", "T", "W"]},
      setting({unset: "aW"}),
    );

    assert.deepEqual(ascii, ["D", "P", "S", "T"]);
  });

  it("turns a letter off that the same setting sets", () => {
    const {ascii} = applyOptionSetting(
      {ascii: []},
      setting({set: "a", unset: "aW"}),
    );

    assert.sameMembers(ascii, ["D", "P", "S", "T"]);
  });

  it("doesn't reset the ASCII letters with ^", () => {
    const result = applyOptionSetting(
      {ascii: ["W"], caseless: true},
      setting({reset: true}),
    );

    assert.deepEqual(result.ascii, ["W"]);
    assert.isFalse(result.caseless);
  });

  it("takes missing ASCII letters for none", () => {
    assert.deepEqual(applyOptionSetting({}, setting({set: "aW"})), {
      ascii: ["W"],
    });

    assert.deepEqual(applyOptionSetting({}, setting({unset: "aW"})), {
      ascii: [],
    });

    assert.deepEqual(
      applyOptionSetting({caseless: false}, setting({set: "i"})),
      {caseless: true},
    );
  });
});

describe("startOptionSettings()", () => {
  const settings = (source) => startOptionSettings(RegexParser.parse(source));

  it("reads NOTEMPTY verb", () => {
    assert.deepEqual(settings("(*NOTEMPTY)a"), {notempty: true});
  });

  it("reads NOTEMPTY_ATSTART verb", () => {
    assert.deepEqual(settings("(*NOTEMPTY_ATSTART)a"), {
      notemptyAtStart: true,
    });
  });
});
