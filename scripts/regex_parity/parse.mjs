"use strict";

// Compiles every pattern of a pattern file with the client's regex engine and prints one JSON line
// per pattern, in the file's order:
//   - {"ast":"<text>","matches":[...]}: the pattern compiled. The text is the compact JSON form of
//     its parsed regex, from RegexCompiler.encodeAst/1. The matches hold one item per subject of the
//     entry: null for no match, "match_limit" or "match_limit_recursion" when matching reached that
//     limit, "crash" when it threw or failed in another way, or a list with the [start,length] of
//     the whole match and then of each group, in bytes, with [-1,0] for an unset group
//   - {"error":[message,position]}: the engine rejected the pattern, with PCRE2's message and byte
//     position
//   - {"crash":"<message>"}: something other than a parse error was thrown
//
// Usage:
//
//   node scripts/regex_parity/parse.mjs <pattern file> <property names file> <Unicode data file>
//
// The pattern file is a JSON array of [source, options], [source, options, subjects] or
// [source, options, subjects, run options] entries. Options are :re atom names, like
// ["unicode","extended"], and "newline:cr" and the like stand for {newline,cr}. Subjects are the
// strings to match the pattern against. With "unicode" the pattern and its subjects are UTF-8,
// otherwise each of their code points is one byte. A pattern that turns UTF on with a start option,
// without "unicode", takes ASCII subjects only.
//
// Run options are an object, and {"match_limit": <number>} is the only one. A match that reaches the
// default limit takes seconds, so a pattern with such a match gets a lower limit in its entry.
//
// The property names file is a JS module with the names \p{...} takes on the server as its default
// export, the literal from Hologram.Compiler.RegexUnicode.names_literal/0.
//
// The Unicode data file is a JS module with what RegexUnicode takes as its default export, the literals
// from Hologram.Compiler.UnicodeLiterals as {unassigned, regex}.
//
// The parity test in test/elixir/hologram/regex/parity_test.exs compares the lines with the
// server's :re.compile/2 and :re.run/2 and the Elixir regex parser.

import {readFileSync} from "node:fs";
import {pathToFileURL} from "node:url";

import Bitstring from "../../assets/js/bitstring.mjs";
import ERTS from "../../assets/js/erts.mjs";
import RegexCompiler from "../../assets/js/erts/regex/regex_compiler.mjs";
import RegexEngine from "../../assets/js/erts/regex/regex_engine.mjs";
import RegexParser from "../../assets/js/erts/regex/regex_parser.mjs";
import RegexUnicode from "../../assets/js/erts/unicode/regex_unicode.mjs";
import Type from "../../assets/js/type.mjs";

// The regex engine's script does this in a browser.
RegexEngine.provideDeps({Bitstring, ERTS, Type});
ERTS.regex = RegexEngine;
RegexCompiler.provideDeps({Bitstring, ERTS, Type});

const {default: propertyNames} = await import(pathToFileURL(process.argv[3]));
RegexCompiler.providePropertyNames(propertyNames);

const {default: unicodeData} = await import(pathToFileURL(process.argv[4]));
ERTS.regexUnicode = new RegexUnicode(unicodeData);

// The server sends its version to a browser. The parity test only compares matches on this one.
ERTS.pcre2Version = "10.48 2026-08-31";

const entries = JSON.parse(readFileSync(process.argv[2], "utf8"));

for (const [source, options, subjects = [], runOptions = {}] of entries) {
  console.log(JSON.stringify(result(source, options, subjects, runOptions)));
}

function binaryOf(source, unicode) {
  if (unicode) return Bitstring.fromText(source);

  const bytes = Array.from(source, (char) => char.codePointAt(0));

  return Bitstring.fromBytes(bytes);
}

function compileOpts(options) {
  return Object.fromEntries(
    options.map((option) => {
      const [name, value] = option.split(":");

      return [name, value ?? true];
    }),
  );
}

function matchResult(compiled, subject, runOptions) {
  try {
    // The engine takes these two compile options as run options
    const match = RegexEngine.match(compiled, subject, {
      anchored: compiled.opts.anchored === true,
      firstline: compiled.opts.firstline === true,
      matchLimit: runOptions.match_limit,
      reportErrors: true,
    });

    if (match === null) return null;
    if (match.limitError !== undefined) return match.limitError;
    if (match.internalError === true) return "crash";

    const offsetMap = RegexEngine.textOffsetMap(subject);

    // Positions are JS string indices, which are byte offsets already outside of unicode mode
    const byteOffset = (index) =>
      compiled.opts.unicode === true ? offsetMap.toByteOffset(index) : index;

    // The first capture is a placeholder, so that group numbers are indices
    return [match, ...match.captures.slice(1)].map((span) => {
      if (span === null) return [-1, 0];

      const start = byteOffset(span.start);

      return [start, byteOffset(span.end) - start];
    });
  } catch {
    return "crash";
  }
}

function result(source, options, subjects, runOptions) {
  const opts = compileOpts(options);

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

    return {
      ast: RegexCompiler.encodeAst(ast),
      matches: subjects.map((subject) =>
        matchResult(compiled, subject, runOptions),
      ),
    };
  } catch (error) {
    return {crash: String(error?.stack ?? error)};
  }
}
