"use strict";

import {assert} from "../../support/helpers.mjs";

import {newerVersions} from "../../../../scripts/unicode_differences/newer_versions.mjs";

const list = listText("17.0", "17.0");

// What the draft ReadMe's redirect leads to when there is no draft.
const emptyFolder = draftFolder(
  [],
  `<p>This directory is currently empty.</p>

<p>
  In the future, it will contain draft data files and charts for a future
  version of the Unicode Character Database and for the synchronized Unicode
  Technical Standards.
</p>
`,
);

const noDraftBody = `# Unicode Draft Data Files & Charts

There is no current draft.
`;

function draftFolder(names, footer = "") {
  const links = names.map((name) => `<a href="${name}">${name}</a>\n`).join("");

  const body = `<title>Index of /Public/draft</title>
<a href="/Public/">Parent Directory</a>
${links}${footer}`;

  return {status: 200, body};
}

function listText(otpVersion, elixirVersion) {
  return `# Written by scripts/unicode_differences/update_list.exs, don't edit.

unicode_version.otp
  ${otpVersion}

unicode_version.elixir
  ${elixirVersion}

unassigned
  0378-0379 0380-0383
`;
}

function readme(kind, version) {
  const body = `# Unicode Standard Data Files & Charts
# © 2026 Unicode®, Inc.

This directory contains ${kind} data files and charts for version ${version} of the
Unicode Character Database and for the synchronized Unicode Technical Standards.

For documentation, see https://www.unicode.org/versions/Unicode${version}/.
`;

  return {status: 200, body};
}

describe("newerVersions()", () => {
  it("newer final version", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "18.0.0"), emptyFolder),
      ["18.0 final"],
    );
  });

  it("newer draft", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.0.0"), readme("draft", "18.0.0")),
      ["18.0 draft"],
    );
  });

  it("newer final version and newer draft", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "18.0.0"), readme("draft", "19.0.0")),
      ["18.0 final", "19.0 draft"],
    );
  });

  it("the same newer version in both", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "18.0.0"), readme("draft", "18.0.0")),
      ["18.0 final"],
    );
  });

  it("draft older than the final version", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "19.0.0"), readme("draft", "18.0.0")),
      ["19.0 final"],
    );
  });

  it("newer minor version", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.1.0"), emptyFolder),
      ["17.1 final"],
    );
  });

  it("ReadMe worded like the one of 17.0", () => {
    const body = `This directory contains the final data files 
for Version 18.0.0 of the Unicode Standard.
`;

    assert.deepStrictEqual(
      newerVersions(list, {status: 200, body}, emptyFolder),
      ["18.0 final"],
    );
  });

  it("nothing newer", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.0.0"), readme("draft", "17.0.0")),
      [],
    );
  });

  it("newer patch version only", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.0.1"), emptyFolder),
      [],
    );
  });

  it("compares with the higher version of the list, as numbers", () => {
    const finalReadme = readme("final", "10.0.0");

    assert.deepStrictEqual(
      newerVersions(listText("9.0", "10.0"), finalReadme, emptyFolder),
      [],
    );

    assert.deepStrictEqual(
      newerVersions(listText("10.0", "9.0"), finalReadme, emptyFolder),
      [],
    );
  });

  it("list with CRLF line ends", () => {
    assert.deepStrictEqual(
      newerVersions(
        list.replaceAll("\n", "\r\n"),
        readme("final", "18.0.0"),
        emptyFolder,
      ),
      ["18.0 final"],
    );
  });

  it("empty draft folder", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.0.0"), emptyFolder),
      [],
    );
  });

  it("draft folder with files but no ReadMe", () => {
    assert.deepStrictEqual(
      newerVersions(
        list,
        readme("final", "18.0.0"),
        draftFolder(["UCA/", "UCD/"]),
      ),
      ["18.0 final"],
    );
  });

  it("draft that says there is no current draft", () => {
    assert.deepStrictEqual(
      newerVersions(list, readme("final", "17.0.0"), {
        status: 200,
        body: noDraftBody,
      }),
      [],
    );
  });

  it("raises when the list doesn't have both versions", () => {
    assert.throws(
      () =>
        newerVersions(
          "unicode_version.otp\n  17.0\n",
          readme("final", "18.0.0"),
          emptyFolder,
        ),
      "the list doesn't have its two Unicode versions",
    );
  });

  it("raises when the final ReadMe has no version", () => {
    assert.throws(
      () => newerVersions(list, {status: 200, body: "Moved."}, emptyFolder),
      "the final ReadMe has no final version:\nMoved.",
    );
  });

  it("raises when the final ReadMe has a draft version", () => {
    assert.throws(
      () => newerVersions(list, readme("draft", "18.0.0"), emptyFolder),
      "the final ReadMe has no final version:",
    );
  });

  it("raises when the final ReadMe isn't a 200", () => {
    assert.throws(
      () => newerVersions(list, {status: 404, body: ""}, emptyFolder),
      "the final ReadMe answers 404",
    );
  });

  it("raises when the draft ReadMe has no version", () => {
    assert.throws(
      () =>
        newerVersions(list, readme("final", "17.0.0"), {
          status: 200,
          body: "Moved.",
        }),
      "the draft ReadMe has no draft version:\nMoved.",
    );
  });

  it("raises when the draft folder has a ReadMe with another name", () => {
    assert.throws(
      () =>
        newerVersions(
          list,
          readme("final", "17.0.0"),
          draftFolder(["UCD/", "README.txt"]),
        ),
      "the draft ReadMe has another name:",
    );
  });

  it("raises when the draft folder says it's empty but has a ReadMe", () => {
    const folder = draftFolder(
      ["README.txt"],
      "<p>This directory is currently empty.</p>",
    );

    assert.throws(
      () => newerVersions(list, readme("final", "17.0.0"), folder),
      "the draft ReadMe has another name:",
    );
  });

  it("raises when the draft ReadMe leads to another folder", () => {
    const body = "<title>Index of /Public</title>";

    assert.throws(
      () => newerVersions(list, readme("final", "17.0.0"), {status: 200, body}),
      "the draft ReadMe has no draft version:",
    );
  });

  it("raises when the draft ReadMe isn't a 200", () => {
    assert.throws(
      () =>
        newerVersions(list, readme("final", "17.0.0"), {
          status: 404,
          body: noDraftBody,
        }),
      "the draft ReadMe answers 404",
    );
  });
});
