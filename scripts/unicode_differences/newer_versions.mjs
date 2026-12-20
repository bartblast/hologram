"use strict";

// Prints the Unicode versions newer than the ones lib/hologram/compiler/unicode_differences.txt was
// made with, one per line, like "18.0 final" or "19.0 draft". Prints nothing when there are none.
//
// Usage:
//
//   node scripts/unicode_differences/newer_versions.mjs

import {realpathSync} from "node:fs";
import {readFile} from "node:fs/promises";
import {fileURLToPath} from "node:url";

const DRAFT_URL = "https://www.unicode.org/Public/draft/ReadMe.txt";
const FINAL_URL = "https://www.unicode.org/Public/UCD/latest/ReadMe.txt";

const LIST_URL = new URL(
  "../../lib/hologram/compiler/unicode_differences.txt",
  import.meta.url,
);

const FETCH_TIMEOUT_MS = 60_000;

const LIST_VERSION_REGEX =
  /^unicode_version\.(?:otp|elixir)\r?\n {2}(\d+\.\d+)\r?$/gm;

// The site redirects to the draft folder when the draft ReadMe is missing there.
const DRAFT_FOLDER_REGEX = /<title>Index of \/Public\/draft\/?<\/title>/i;

const NO_DRAFT_REGEX = /there\s+is\s+no\s+current\s+draft/i;

const README_LINK_REGEX = /href="[^"]*read_?me[^"]*"/i;

// Only the major and minor versions count, like in the list. The wording changes a bit between
// versions: the one of 17.0 was "final data files for Version 17.0.0".
const README_VERSION_REGEX =
  /(final|draft)\s+data\s+files\s+(?:and\s+charts\s+)?for\s+version\s+(\d+\.\d+)\.\d+/i;

// Returns the lines to print, given the text of the list and the responses of the two ReadMe files,
// each with its status and body. Throws when a response isn't one it knows, because a changed page
// would otherwise look like no news.
export function newerVersions(listText, finalResponse, draftResponse) {
  const currentVersion = listVersion(listText);
  const finalVersion = readmeVersion(finalResponse, "final");

  const draftVersion = hasNoDraft(draftResponse)
    ? null
    : readmeVersion(draftResponse, "draft");

  const lines = [];

  if (compareVersions(finalVersion, currentVersion) > 0) {
    lines.push(`${finalVersion} final`);
  }

  // A draft that isn't newer than the final version is an outdated one.
  if (
    draftVersion &&
    compareVersions(draftVersion, currentVersion) > 0 &&
    compareVersions(draftVersion, finalVersion) > 0
  ) {
    lines.push(`${draftVersion} draft`);
  }

  return lines;
}

function compareVersions(version1, version2) {
  const [major1, minor1] = version1.split(".").map(Number);
  const [major2, minor2] = version2.split(".").map(Number);

  return major1 - major2 || minor1 - minor2;
}

async function fetchReadme(url) {
  const response = await fetch(url, {
    signal: AbortSignal.timeout(FETCH_TIMEOUT_MS),
  });

  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const body = await response.text();

  return {status: response.status, body};
}

// The draft folder may have files before it has a ReadMe, and there is no version to report until
// then. A ReadMe with another name isn't a missing one.
function hasNoDraft({status, body}) {
  if (status !== 200) {
    return false;
  }

  if (!DRAFT_FOLDER_REGEX.test(body)) {
    return NO_DRAFT_REGEX.test(body);
  }

  if (README_LINK_REGEX.test(body)) {
    throw new Error(`the draft ReadMe has another name:\n${body}`);
  }

  return true;
}

// Returns the higher one of the list's two versions.
function listVersion(listText) {
  const versions = Array.from(
    listText.matchAll(LIST_VERSION_REGEX),
    ([_entry, version]) => version,
  );

  if (versions.length !== 2) {
    throw new Error("the list doesn't have its two Unicode versions");
  }

  return versions.sort(compareVersions)[1];
}

// The kind is "final" or "draft".
function readmeVersion({status, body}, kind) {
  if (status !== 200) {
    throw new Error(`the ${kind} ReadMe answers ${status}`);
  }

  const match = body.match(README_VERSION_REGEX);

  if (match?.[1].toLowerCase() !== kind) {
    throw new Error(`the ${kind} ReadMe has no ${kind} version:\n${body}`);
  }

  return match[2];
}

// The tests import this file, and then nothing is fetched.
if (realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [listText, finalResponse, draftResponse] = await Promise.all([
    readFile(LIST_URL, "utf8"),
    fetchReadme(FINAL_URL),
    fetchReadme(DRAFT_URL),
  ]);

  for (const line of newerVersions(listText, finalResponse, draftResponse)) {
    console.log(line);
  }
}
