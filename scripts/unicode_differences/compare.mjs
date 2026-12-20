"use strict";

// Runs the comparer in Node and prints the differences as JSON.
//
// Usage:
//
//   node scripts/unicode_differences/compare.mjs <input>
//
// The input is a JS module whose default export is what compare() in compare_core.mjs takes.

import {resolve} from "node:path";
import {pathToFileURL} from "node:url";

import {compare} from "./compare_core.mjs";

const {default: input} = await import(pathToFileURL(resolve(process.argv[2])));

console.log(JSON.stringify(compare(input)));
