"use strict";

// Runs the comparer in Node and prints the differences as JSON.
//
// Usage:
//
//   node scripts/unicode_differences/compare.mjs <input>
//
// The input is a JS module whose default export has the server's answers under "answers" and the
// client literals under "literals".

import {resolve} from "node:path";
import {pathToFileURL} from "node:url";

import {compareStrings} from "./compare_core.mjs";

const {default: input} = await import(pathToFileURL(resolve(process.argv[2])));

console.log(
  JSON.stringify({
    strings: compareStrings(input.answers.strings, input.literals),
  }),
);
