"use strict";

// Compiles every pattern of a pattern file with the client's regex engine and prints one JSON line
// per pattern, in the file's order:
//   - {"ast":"<text>"}: the pattern compiled, and the text is the compact JSON form of its parsed
//     regex, from RegexCompiler.encodeAst/1
//   - {"error":[message,position]}: the engine rejected the pattern, with PCRE2's message and byte
//     position
//   - {"crash":"<message>"}: something other than a parse error was thrown
//
// Usage:
//
//   node scripts/regex_parity/parse.mjs <pattern file>
//
// The pattern file is a JSON array of [source, options] entries, options as :re atom names, like
// ["unicode","extended"]. With "unicode" the pattern is the source's UTF-8, otherwise each code
// point of the source is one byte.
//
// The parity test in test/elixir/hologram/regex/parity_test.exs compares the lines with the
// server's :re.compile/2 and the Elixir regex parser.

import {readFileSync} from "node:fs";

import Bitstring from "../../assets/js/bitstring.mjs";
import ERTS from "../../assets/js/erts.mjs";
import RegexCompiler from "../../assets/js/erts/regex/regex_compiler.mjs";
import RegexEngine from "../../assets/js/erts/regex/regex_engine.mjs";
import RegexParser from "../../assets/js/erts/regex/regex_parser.mjs";
import Type from "../../assets/js/type.mjs";

// The regex engine's script does this in a browser.
RegexEngine.provideDeps({Bitstring, ERTS, Type});
ERTS.regex = RegexEngine;
RegexCompiler.provideDeps({Bitstring, ERTS, Type});

const entries = JSON.parse(readFileSync(process.argv[2], "utf8"));

for (const [source, options] of entries) {
  console.log(JSON.stringify(result(source, options)));
}

function binaryOf(source, unicode) {
  if (unicode) return Bitstring.fromText(source);

  const bytes = Array.from(source, (char) => char.codePointAt(0));

  return Bitstring.fromBytes(bytes);
}

function result(source, options) {
  const opts = Object.fromEntries(options.map((option) => [option, true]));

  try {
    const compiled = RegexCompiler.compileBinary(
      binaryOf(source, opts.unicode === true),
      opts,
    );

    if (compiled.error) {
      return {error: [compiled.error.message, compiled.error.position]};
    }

    // A fresh parse of what compile decoded, with the options it used, so nothing compile did to
    // its AST shows.
    const ast = RegexParser.parse(compiled.source, compiled.opts);

    return {ast: RegexCompiler.encodeAst(ast)};
  } catch (error) {
    return {crash: String(error?.stack ?? error)};
  }
}
