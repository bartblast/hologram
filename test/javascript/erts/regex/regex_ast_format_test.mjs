"use strict";

import {assert, defineRuntimeGlobals} from "../../support/helpers.mjs";

import {readFileSync} from "node:fs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import RegexAstEncoder from "../../../../assets/js/erts/regex/regex_ast_encoder.mjs";
import RegexAstFormat from "../../../../assets/js/erts/regex/regex_ast_format.mjs";
import RegexCompiler from "../../../../assets/js/erts/regex/regex_compiler.mjs";
import RegexParser from "../../../../assets/js/erts/regex/regex_parser.mjs";

defineRuntimeGlobals();

const lit = (char) => ({type: "literal", codePoint: char.codePointAt(0)});

const concat = (...items) => ({type: "concatenation", items: items});

const dot = {type: "dot"};

const conditional = (condition) => ({
  type: "conditional",
  condition: condition,
  yes: lit("a"),
  no: null,
});

// The parity test's patterns, as [source, options] entries, some with a list of subjects after the
// options, and then an object with run options. Without "unicode" each code point of the source is
// one byte, and "newline:cr" and the like stand for the newline option.
const PATTERNS = JSON.parse(
  readFileSync(
    new URL("../../../elixir/support/regex_patterns.json", import.meta.url),
    "utf8",
  ),
);

function assertFormat(ast, text) {
  assert.equal(RegexAstEncoder.encode(ast), text);
  assert.deepStrictEqual(RegexAstFormat.decode(JSON.parse(text)), ast);
}

describe("RegexAstFormat", () => {
  describe("nodes", () => {
    it("concatenation", () => {
      assertFormat(concat(dot, dot), "[0,[[9],[9]]]");
    });

    it("alternation", () => {
      assertFormat(
        {type: "alternation", branches: [lit("a"), lit("b")]},
        '[1,["ab"]]',
      );
    });

    it("quantifier", () => {
      assertFormat(
        {
          type: "quantifier",
          min: 1,
          max: null,
          mode: "greedy",
          item: {type: "shorthand", letter: "d", negated: false},
        },
        '[2,1,null,0,[5,"d",0]]',
      );
    });

    it("class", () => {
      assertFormat(
        {
          type: "class",
          negated: true,
          items: [{type: "range", from: 97, to: 122}, lit("_")],
        },
        '[3,1,[[4,97,122],"_"]]',
      );
    });

    it("range", () => {
      assertFormat({type: "range", from: 97, to: 122}, "[4,97,122]");
    });

    it("shorthand", () => {
      assertFormat(
        {type: "shorthand", letter: "w", negated: true},
        '[5,"w",1]',
      );
    });

    it("posixClass", () => {
      assertFormat(
        {type: "posixClass", name: "alpha", negated: false},
        '[6,"alpha",0]',
      );
    });

    it("unicodeProperty", () => {
      assertFormat(
        {type: "unicodeProperty", name: "Lu", negated: true},
        '[7,"Lu",1]',
      );
    });

    it("anchor", () => {
      assertFormat({type: "anchor", kind: "wordBoundary"}, "[8,5]");
    });

    it("dot", () => {
      assertFormat(dot, "[9]");
    });

    it("notNewline", () => {
      assertFormat({type: "notNewline"}, "[10]");
    });

    it("newlineSequence", () => {
      assertFormat({type: "newlineSequence"}, "[11]");
    });

    it("graphemeCluster", () => {
      assertFormat({type: "graphemeCluster"}, "[12]");
    });

    it("singleByte", () => {
      assertFormat({type: "singleByte"}, "[13]");
    });

    it("matchStartReset", () => {
      assertFormat({type: "matchStartReset"}, "[14]");
    });

    it("nonCapturingGroup", () => {
      assertFormat({type: "nonCapturingGroup", content: lit("a")}, '[15,"a"]');
    });

    it("branchResetGroup", () => {
      assertFormat(
        {
          type: "branchResetGroup",
          content: {type: "alternation", branches: [lit("a"), lit("b")]},
        },
        '[16,[1,["ab"]]]',
      );
    });

    it("scriptRun", () => {
      assertFormat(
        {type: "scriptRun", atomic: true, content: concat(lit("a"), lit("b"))},
        '[17,1,"ab"]',
      );
    });

    it("optionGroup", () => {
      assertFormat(
        {
          type: "optionGroup",
          reset: false,
          set: "i",
          unset: "",
          content: lit("a"),
        },
        '[18,0,"i","","a"]',
      );
    });

    it("optionSetting", () => {
      assertFormat(
        {type: "optionSetting", reset: true, set: "", unset: "x"},
        '[19,1,"","x"]',
      );
    });

    it("lookaround", () => {
      assertFormat(
        {
          type: "lookaround",
          direction: "behind",
          negated: true,
          atomic: false,
          content: lit("a"),
          lengths: [1, [0, 2]],
        },
        '[20,1,1,0,"a",[1,[0,2]]]',
      );
    });

    it("lookaround without lengths", () => {
      assertFormat(
        {
          type: "lookaround",
          direction: "behind",
          negated: true,
          atomic: false,
          content: lit("a"),
          lengths: null,
        },
        '[20,1,1,0,"a"]',
      );
    });

    it("backreference", () => {
      assertFormat({type: "backreference", number: 1, name: null}, "[21,1]");
    });

    it("subroutine", () => {
      assertFormat(
        {type: "subroutine", number: null, name: "n"},
        '[22,null,"n"]',
      );
    });

    it("conditional", () => {
      assertFormat(
        {
          type: "conditional",
          condition: {kind: "define"},
          yes: lit("a"),
          no: lit("b"),
        },
        '[23,[30],"a","b"]',
      );
    });

    it("verb", () => {
      assertFormat({type: "verb", verb: "mark", name: "x"}, '[24,3,"x"]');
    });

    it("startOption", () => {
      assertFormat(
        {type: "startOption", name: "LIMIT_MATCH", value: 10},
        '[25,"LIMIT_MATCH",10]',
      );
    });

    it("group", () => {
      assertFormat(
        {type: "group", number: 1, name: "n", content: lit("a")},
        '[26,1,"n","a"]',
      );
    });

    it("atomicGroup", () => {
      assertFormat({type: "atomicGroup", content: lit("a")}, '[27,"a"]');
    });

    it("assertion condition", () => {
      assertFormat(
        conditional({
          kind: "assertion",
          assertion: {
            type: "lookaround",
            direction: "ahead",
            negated: false,
            atomic: true,
            content: lit("b"),
            lengths: null,
          },
        }),
        '[23,[28,[20,0,0,1,"b"]],"a"]',
      );
    });

    it("group condition", () => {
      assertFormat(
        conditional({kind: "group", number: 1, name: null}),
        '[23,[29,1],"a"]',
      );
    });

    it("define condition", () => {
      assertFormat(conditional({kind: "define"}), '[23,[30],"a"]');
    });

    it("recursion condition", () => {
      assertFormat(
        conditional({kind: "recursion", number: null, name: "n"}),
        '[23,[31,null,"n"],"a"]',
      );
    });

    it("version condition", () => {
      assertFormat(
        conditional({kind: "version", gte: true, major: 10, minor: 4}),
        '[23,[32,1,10,4],"a"]',
      );
    });

    it("classOperation", () => {
      assertFormat(
        {
          type: "classOperation",
          operator: "subtract",
          operands: [
            {
              type: "class",
              negated: false,
              items: [{type: "range", from: 97, to: 122}],
            },
            {
              type: "classOperation",
              operator: "not",
              operands: [{type: "class", negated: true, items: [lit("m")]}],
            },
          ],
        },
        '[33,2,[[3,0,[[4,97,122]]],[33,4,[[3,1,["m"]]]]]]',
      );
    });
  });

  describe("literals", () => {
    it("merges neighbouring literals in a list into one string", () => {
      assertFormat(
        concat(lit("r"), lit("o"), dot, lit("m"), lit("s"), lit(" ")),
        '[0,["ro",[9],"ms "]]',
      );
    });

    it("writes a literal in a + place as a one-code-point string", () => {
      assertFormat(lit("a"), '"a"');
    });

    it("writes a concatenation of only literals in a + place as a string", () => {
      assertFormat(concat(lit("a"), lit("b")), '"ab"');
    });

    it("writes an empty concatenation as an empty string", () => {
      assertFormat(concat(), '""');
    });

    it("writes a concatenation of exactly one literal as a tagged node", () => {
      assertFormat(concat(lit("a")), '[0,["a"]]');
    });

    it("writes a concatenation of literals in a list as a tagged node", () => {
      assertFormat(
        {
          type: "alternation",
          branches: [concat(lit("a"), lit("b")), lit("c")],
        },
        '[1,[[0,["ab"]],"c"]]',
      );
    });

    it("writes an empty concatenation in a list as a tagged node", () => {
      assertFormat(
        {type: "alternation", branches: [lit("a"), concat()]},
        '[1,["a",[0,[]]]]',
      );
    });

    it("writes an astral literal in a list", () => {
      assertFormat(concat(lit("😀"), lit("a"), dot), '[0,["😀a",[9]]]');
    });

    it("writes an astral literal in a + place as a literal", () => {
      assertFormat(lit("😀"), '"😀"');
    });

    it("writes a concatenation of astral literals in a + place", () => {
      assertFormat(concat(lit("😀"), lit("😀")), '"😀😀"');
    });

    it("writes a literal with a code point below 256 as its char", () => {
      assertFormat(lit("é"), '"é"');
    });
  });

  describe("fields", () => {
    it("writes a group of the full pattern room (\\d+)", () => {
      assertFormat(
        concat(lit("r"), lit("o"), lit("o"), lit("m"), lit(" "), {
          type: "group",
          number: 1,
          name: null,
          content: {
            type: "quantifier",
            min: 1,
            max: null,
            mode: "greedy",
            item: {type: "shorthand", letter: "d", negated: false},
          },
        }),
        '[0,["room ",[26,1,null,[2,1,null,0,[5,"d",0]]]]]',
      );
    });

    it("writes start options before the pattern's items", () => {
      assertFormat(
        concat({type: "startOption", name: "UTF", value: null}, lit("a")),
        '[0,[[25,"UTF"],"a"]]',
      );
    });

    it("throws on a value missing from its value table", () => {
      assert.throws(
        () => RegexAstEncoder.encode({type: "anchor", kind: "unknown"}),
        Error,
        "unknown regex AST value: unknown",
      );
    });

    it("drops trailing nulls", () => {
      assertFormat({type: "verb", verb: "accept", name: null}, "[24,0]");
    });

    it("drops all trailing null fields", () => {
      assertFormat(
        conditional({kind: "recursion", number: null, name: null}),
        '[23,[31],"a"]',
      );
    });

    it("keeps a trailing false", () => {
      assertFormat(
        {type: "shorthand", letter: "d", negated: false},
        '[5,"d",0]',
      );
    });

    it("keeps a null in the middle", () => {
      assertFormat(
        {type: "group", number: null, name: null, content: lit("a")},
        '[26,null,null,"a"]',
      );
    });

    it("writes a startOption without a value", () => {
      assertFormat(
        {type: "startOption", name: "UTF", value: null},
        '[25,"UTF"]',
      );
    });
  });

  describe("value tables", () => {
    ["greedy", "lazy", "possessive"].forEach((mode, index) => {
      it(`quantifier mode ${mode}`, () => {
        assertFormat(
          {type: "quantifier", min: 0, max: 1, mode: mode, item: lit("a")},
          `[2,0,1,${index},"a"]`,
        );
      });
    });

    [
      "lineStart",
      "lineEnd",
      "subjectStart",
      "subjectEnd",
      "subjectEndBeforeFinalNewline",
      "wordBoundary",
      "nonWordBoundary",
      "matchStart",
    ].forEach((kind, index) => {
      it(`anchor kind ${kind}`, () => {
        assertFormat({type: "anchor", kind: kind}, `[8,${index}]`);
      });
    });

    ["ahead", "behind"].forEach((direction, index) => {
      it(`lookaround direction ${direction}`, () => {
        assertFormat(
          {
            type: "lookaround",
            direction: direction,
            negated: false,
            atomic: true,
            content: lit("a"),
            lengths: null,
          },
          `[20,${index},0,1,"a"]`,
        );
      });
    });

    ["accept", "commit", "fail", "mark", "prune", "skip", "then"].forEach(
      (verb, index) => {
        it(`verb ${verb}`, () => {
          assertFormat(
            {type: "verb", verb: verb, name: "x"},
            `[24,${index},"x"]`,
          );
        });
      },
    );

    ["and", "or", "subtract", "xor", "not"].forEach((operator, index) => {
      it(`class operator ${operator}`, () => {
        assertFormat(
          {
            type: "classOperation",
            operator: operator,
            operands: [{type: "class", negated: false, items: [lit("a")]}],
          },
          `[33,${index},[[3,0,["a"]]]]`,
        );
      });
    });
  });

  describe("string escaping", () => {
    it("escapes control characters below 0x20 with lowercase hex", () => {
      assertFormat(lit("\u001f"), '"\\u001f"');
    });

    it("escapes a newline as \\n", () => {
      assertFormat(lit("\n"), '"\\n"');
    });

    it("escapes a double quote and a backslash", () => {
      assertFormat(concat(lit('"'), lit("\\")), '"\\"\\\\"');
    });

    it("writes U+007F raw", () => {
      assertFormat(lit("\u007f"), '"\u007f"');
    });

    it("writes U+2028 raw", () => {
      assertFormat(lit("\u2028"), '"\u2028"');
    });

    it("escapes a string field", () => {
      assertFormat(
        {type: "verb", verb: "mark", name: 'a"\t'},
        '[24,3,"a\\"\\t"]',
      );
    });
  });

  describe("decoding a value that is not a parsed regex", () => {
    const texts = {
      null: "null",
      "a number": "5",
      "an unknown tag": "[99]",
      "a missing node": "[2,1,null,0]",
      "a missing list": "[1]",
      "a missing boolean": '[5,"d"]',
      "an unknown enumerated value": '[2,1,null,9,"a"]',
      "a list that is not an array": '[1,"ab"]',
    };

    for (const [name, text] of Object.entries(texts)) {
      it(`throws on ${name}`, () => {
        assert.throws(() => RegexAstFormat.decode(JSON.parse(text)));
      });
    }
  });

  // The same version as in test/elixir/hologram/regex/ast_format_test.exs
  it("VERSION", () => {
    assert.equal(RegexAstFormat.VERSION, "0001");
  });

  it("decodes the encoded tree of each parity test pattern back to the tree", () => {
    let parsedCount = 0;

    for (const [source, options] of PATTERNS) {
      const opts = Object.fromEntries(
        options.map((option) => {
          const [name, value] = option.split(":");

          return [name, value ?? true];
        }),
      );

      const binary = opts.unicode
        ? Bitstring.fromText(source)
        : Bitstring.fromBytes(
            Array.from(source, (char) => char.codePointAt(0)),
          );

      const compiled = RegexCompiler.compileBinary(binary, opts);

      if (compiled.error) continue;

      const ast = RegexParser.parse(compiled.source, compiled.opts);
      parsedCount++;

      assert.deepStrictEqual(
        RegexAstFormat.decode(JSON.parse(RegexAstEncoder.encode(ast))),
        ast,
        `${source} ${options}`,
      );
    }

    assert.isAbove(parsedCount, 0);
  });
});
