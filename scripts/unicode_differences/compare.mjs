"use strict";

// Runs the comparer in Node and prints the differences as JSON.
//
// Usage:
//
//   node scripts/unicode_differences/compare.mjs <input>
//
// The input is a JS module whose default export has the server's answers under "answers", by part,
// and the client literals under "literals". Only the parts that have answers are compared.

import {resolve} from "node:path";
import {pathToFileURL} from "node:url";

import {
  compareIdentifiers,
  compareRegex,
  compareStrings,
} from "./compare_core.mjs";

const COMPARERS = {
  identifiers: compareIdentifiers,
  regex: compareRegex,
  strings: compareStrings,
};

const {default: input} = await import(pathToFileURL(resolve(process.argv[2])));

const differences = Object.entries(input.answers).map(([part, answers]) => [
  part,
  COMPARERS[part](answers, input.literals),
]);

console.log(JSON.stringify(Object.fromEntries(differences)));
