"use strict";

// A mocha reporter that writes the tests, the top-level describes and the Client-only marks of the
// loaded test files as JSON to the path in the HOLOGRAM_CONSISTENCY_REPORT env variable. It runs under
// --dry-run, for Hologram.Test.ConsistencyTests, which documents the format.

const fs = require("node:fs");
const {fileURLToPath} = require("node:url");

const {Linter} = require("../../../assets/node_modules/eslint");

// The index is an ES module, whose shape under require() depends on the Node.js version.
const Mocha = require("../../../assets/node_modules/mocha/lib/mocha.cjs");

const {Suite} = Mocha;

const MARK_REGEX = /^Client-only\b(?::(.*))?/;

const callSites = new WeakMap();

const reports = new Map();

// Mocha stops at the first file that doesn't parse, so such files are left out of the run.
const loadFilesAsync = Mocha.prototype.loadFilesAsync;
Mocha.prototype.loadFilesAsync = function (...args) {
  for (const path of this.files) {
    reports.set(path, readFile(path));
  }

  this.files = this.files.filter((path) => !reports.get(path).parse_error);

  return loadFilesAsync.apply(this, args);
};

for (const name of ["addSuite", "addTest"]) {
  const original = Suite.prototype[name];

  Suite.prototype[name] = function (child) {
    callSites.set(child, currentCallSites());
    return original.call(this, child);
  };
}

function addTests(suite) {
  for (const test of suite.tests) {
    reports
      .get(test.file)
      .tests.push({lines: linesInFile(test), titles: test.titlePath()});
  }

  suite.suites.forEach(addTests);
}

function currentCallSites() {
  const prepareStackTrace = Error.prepareStackTrace;
  Error.prepareStackTrace = (_error, sites) => sites;

  try {
    return new Error().stack.map((site) => ({
      file: site.getFileName(),
      line: site.getLineNumber(),
    }));
  } finally {
    Error.prepareStackTrace = prepareStackTrace;
  }
}

// The stack has the real path of the file, which differs when a symlink leads to it.
function linesInFile(child) {
  const realPath = fs.realpathSync(child.file);

  const lines = callSites
    .get(child)
    .filter(
      ({file}) => file?.startsWith("file:") && fileURLToPath(file) === realPath,
    )
    .map(({line}) => line);

  // Node.js runs an imported file before the one that imports it.
  if (lines.length === 0) {
    throw new Error(
      `"${child.title}" in ${child.file} is declared while another file is imported`,
    );
  }

  return lines;
}

function readFile(path) {
  const linter = new Linter();

  const messages = linter.verify(fs.readFileSync(path, "utf8"), {
    languageOptions: {ecmaVersion: "latest", sourceType: "module"},
  });

  const report = {describes: [], marks: [], parse_error: null, path, tests: []};
  const fatal = messages.find((message) => message.fatal);

  if (fatal) {
    report.parse_error = {line: fatal.line ?? 1, message: fatal.message};
  } else {
    report.marks = readMarks(linter.getSourceCode());
  }

  return report;
}

function readMarks(sourceCode) {
  const statements = statementsByLine(sourceCode);
  const comments = sourceCode.getAllComments().filter(isLineComment);

  // The comments that have their line for themselves.
  const ownLineTexts = new Map();
  for (const {loc, value} of comments) {
    if (startsLine(sourceCode, loc)) {
      ownLineTexts.set(loc.start.line, value.trim());
    }
  }

  const marks = [];

  for (const {loc, value} of comments) {
    const match = value.trim().match(MARK_REGEX);
    if (!match) continue;

    const line = loc.start.line;
    const mark = {line, reason: match[1]?.trim() ?? null, statement: null};
    marks.push(mark);

    if (!ownLineTexts.has(line)) continue;

    let nextLine = line + 1;
    let inReason = mark.reason !== null;

    for (; ownLineTexts.has(nextLine); nextLine++) {
      const text = ownLineTexts.get(nextLine);

      if (MARK_REGEX.test(text)) inReason = false;

      if (inReason && !text.startsWith("eslint-")) {
        mark.reason = `${mark.reason} ${text}`.trim();
      }
    }

    mark.statement = statements.get(nextLine) ?? null;
  }

  return marks;
}

function isLineComment(comment) {
  return comment.type === "Line";
}

function startsLine(sourceCode, {start}) {
  const line = sourceCode.lines[start.line - 1];

  return line.slice(0, start.column).trim() === "";
}

// The first and last line of the statement that each line starts with.
function statementsByLine(sourceCode) {
  const statements = new Map();

  const visit = (node) => {
    if (
      /(Statement|Declaration)$/.test(node.type) &&
      node.type !== "BlockStatement" &&
      startsLine(sourceCode, node.loc)
    ) {
      statements.set(node.loc.start.line, [
        node.loc.start.line,
        node.loc.end.line,
      ]);
    }

    for (const key of sourceCode.visitorKeys[node.type]) {
      [node[key]].flat().filter(Boolean).forEach(visit);
    }
  };

  visit(sourceCode.ast);

  return statements;
}

module.exports = class {
  constructor({suite: root}) {
    for (const suite of root.suites) {
      reports.get(suite.file).describes.push(linesInFile(suite)[0]);
    }

    addTests(root);

    fs.writeFileSync(
      process.env.HOLOGRAM_CONSISTENCY_REPORT,
      JSON.stringify([...reports.values()]),
    );
  }
};
