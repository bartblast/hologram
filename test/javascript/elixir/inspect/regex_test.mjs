"use strict";

import {
  assert,
  assertBoxedError,
  assertTermRefused,
  buildBadMapErrorMsg,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
  inspectOptsFixture,
  raiseWithFrames,
  withQueryTermFixture,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import Deserializer from "../../../../assets/js/deserializer.mjs";
import * as Elixir_Inspect_Regex from "../../../../assets/js/elixir/inspect/regex.mjs";
import ERTS from "../../../../assets/js/erts.mjs";
import InspectAlgebra from "../../../../assets/js/inspect_algebra.mjs";
import Serializer from "../../../../assets/js/serializer.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

const atom = Type.atom;
const list = Type.list;

function regexFixture(source, opts = list()) {
  return Type.struct("Regex", [
    [atom("opts"), opts],
    [atom("re_pattern"), Type.nil()],
    [
      atom("source"),
      typeof source === "string" ? Type.bitstring(source) : source,
    ],
  ]);
}

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/inspect/regex_test.exs
// Always update both together.
//
// More documents are compared with Elixir's in test/elixir/hologram/compiler/bytecode/differential/inspect_test.exs.

describe("Elixir_Inspect_Regex", () => {
  describe("inspect/2", () => {
    const inspect = Elixir_Inspect_Regex["inspect/2"];

    const inspectText = (term, opts = {}) => {
      const result = inspect(term, inspectOptsFixture(opts));

      return InspectAlgebra.format(
        Type.isTuple(result) ? Type.tupleGet(result, 0) : result,
        80,
      );
    };

    const newline = Type.tuple([atom("newline"), atom("anycrlf")]);

    for (const [letter, opts] of [
      ["E", [atom("export")]],
      ["U", [atom("ungreedy")]],
      ["f", [atom("firstline")]],
      ["i", [atom("caseless")]],
      ["m", [atom("multiline")]],
      ["s", [atom("dotall"), newline]],
      ["u", [atom("unicode"), atom("ucp")]],
      ["x", [atom("extended")]],
    ]) {
      it(`modifier ${letter}`, () => {
        assert.equal(
          inspectText(regexFixture("a", list(opts))),
          `~r/a/${letter}`,
        );
      });
    }

    it("several modifiers, in the reverse order of the options", () => {
      const opts = list([
        atom("caseless"),
        atom("dotall"),
        newline,
        atom("multiline"),
      ]);

      assert.equal(inspectText(regexFixture("a", opts)), "~r/a/msi");
    });

    it("options that no modifier stands for", () => {
      for (const [opts, expected] of [
        [
          list([atom("caseless"), atom("anchored")]),
          'Regex.compile!("a/\\"", [:caseless, :anchored])',
        ],
        [list([atom("dotall")]), 'Regex.compile!("a/\\"", [:dotall])'],
        [
          list([atom("unicode,ucp")]),
          'Regex.compile!("a/\\"", [:"unicode,ucp"])',
        ],
        [
          list([atom("ucp"), atom("unicode")]),
          'Regex.compile!("a/\\"", [:ucp, :unicode])',
        ],
        [
          Type.improperList([atom("caseless"), atom("multiline")]),
          'Regex.compile!("a/\\"", [:caseless | :multiline])',
        ],
      ]) {
        assert.equal(inspectText(regexFixture('a/"', opts)), expected);
      }
    });

    it("escapes in the source", () => {
      for (const [source, expected] of [
        ["", "~r//"],
        ["a/b", "~r/a\\/b/"],
        ["a\\/b", "~r/a\\/b/"],
        ["a\\\\/b", "~r/a\\\\\\/b/"],
        ["#{a}", "~r/\\#{a}/"],
        ["\\#{a}", "~r/\\#{a}/"],
        ["#a", "~r/#a/"],
        ['"\\d"', '~r/"\\d"/'],
        ["\0\x07\b\x1B\x7F", "~r/\\0\\a\\x08\\x1B\\x7F/"],
        ["\f\n\r\t\v", "~r/\\f\\n\\r\\t\\v/"],
        ["é日😀", "~r/é日😀/"],
        ["\u200B\uFEFF", "~r/\\u200B\\uFEFF/"],
        [Bitstring.fromBytes([97, 255, 47]), "~r/a\\xFF\\//"],
      ]) {
        assert.equal(inspectText(regexFixture(source)), expected);
      }
    });

    // Client-only: only the client reads the wire format and restores page snapshots.
    describe("regex the server sent", () => {
      // The struct ~r/(a)b/iu
      const sent =
        '[4,{"t":"m","d":[["are_pattern",{"t":"t","d":["are_pattern","i1","i1","i0",{"t":"r","n":"jnonode@nohost","c":0,"i":[80213,907673603,1311398366]}]}],["aopts",{"t":"l","d":["aunicode","aucp","acaseless"]}],["asource","s(a)b"],["a__struct__","aElixir.Regex"]],"p":[0,[[26,1,null,"a"],"b"]]}]';

      beforeEach(() => {
        ERTS.regexPatternRegistry.clear();
      });

      it("that nothing ran yet", () => {
        assert.equal(inspectText(Deserializer.deserialize(sent)), "~r/(a)b/iu");
      });

      it("restored from a page snapshot", () => {
        const snapshot = Serializer.serialize(
          Deserializer.deserialize(sent),
          "client",
        );

        ERTS.regexPatternRegistry.clear();

        assert.equal(
          inspectText(Deserializer.deserialize(snapshot)),
          "~r/(a)b/iu",
        );
      });
    });

    // Client-only: the server always has the regex engine.
    it("prints a map when no regex engine is loaded", () => {
      const originalEngine = ERTS.regex;
      ERTS.regex = null;

      try {
        assert.equal(
          inspectText(regexFixture("a"), {
            custom_options: Type.keywordList([
              [atom("sort_maps"), Type.boolean(true)],
            ]),
          }),
          '%{__struct__: Regex, opts: [], re_pattern: nil, source: "a"}',
        );
      } finally {
        ERTS.regex = originalEngine;
      }
    });

    describe("syntax_colors", () => {
      const opts = {
        syntax_colors: Type.keywordList([
          [atom("regex"), atom("red")],
          [atom("string"), atom("blue")],
        ]),
      };

      it("colors a literal", () => {
        assert.equal(
          inspectText(regexFixture("a", list([atom("caseless")])), opts),
          "\x1b[31m~r/a/i\x1b[0m",
        );
      });

      it("colors only the parts of the Regex.compile! form", () => {
        assert.equal(
          inspectText(regexFixture("a", list([atom("anchored")])), opts),
          'Regex.compile!(\x1b[34m"a"\x1b[0m, [:anchored])',
        );
      });
    });

    it("raises FunctionClauseError for a source that isn't a binary", () => {
      assertBoxedError(
        () => inspectText(regexFixture(atom("a"))),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("Inspect.Regex.normalize/2", [
          atom("a"),
          Type.bitstring(""),
        ]),
      );
    });

    it("raises FunctionClauseError for options that aren't an %Inspect.Opts{}", () => {
      const args = [Type.bitstring("~r/a/"), atom("regex"), list()];

      assertTermRefused("Inspect.Regex", inspect, [regexFixture("a"), list()], {
        errorType: "FunctionClauseError",
        message: buildFunctionClauseErrorMsg(
          "Inspect.Algebra.color_doc/3",
          args,
        ),
        frames: [
          ["Inspect.Algebra", "color_doc", args],
          ["my_module", "my_fun", 1],
        ],
      });
    });

    // Client-only: the server always has the regex engine.
    //
    // Without the engine a regex prints as a map, so it's refused like one
    it("raises BadMapError for options that aren't a map without the regex engine", () => {
      const originalEngine = ERTS.regex;
      ERTS.regex = null;

      try {
        assertBoxedError(
          () => inspect(regexFixture("a"), list()),
          "BadMapError",
          buildBadMapErrorMsg(list()),
        );
      } finally {
        ERTS.regex = originalEngine;
      }
    });

    describe("raises FunctionClauseError", () => {
      const originalEngine = ERTS.regex;

      afterEach(() => {
        ERTS.regex = originalEngine;
      });

      const assertRefused = () => {
        for (const args of [
          [atom("a"), inspectOptsFixture()],
          [Type.map(), inspectOptsFixture()],
          [regexFixture("a", atom("a")), inspectOptsFixture()],
        ]) {
          assertBoxedError(
            () => inspect(...args),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg("Inspect.Regex.inspect/2", args),
          );
        }
      };

      it("with the regex engine", () => {
        assertRefused();
      });

      // Client-only: the server always has the regex engine.
      it("without the regex engine", () => {
        ERTS.regex = null;

        assertRefused();
      });
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses a query term an inspect_fun gives for a document with its struct in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        const opts = inspectOptsFixture({
          inspect_fun: Type.compiledFunction(
            atom("my_module"),
            "-my_fun/0-fun-0-",
            2,
            0,
            12345,
            [],
            () => term,
          ),
        });

        const error = raiseWithFrames(() =>
          inspect(regexFixture("a", list([atom("anchored")])), opts),
        );

        const [{module, function: name, arityOrArgs}] = error.stacktrace;

        assert.deepStrictEqual(
          [module, name, arityOrArgs],
          ["Inspect.Algebra", "concat", list([struct, Type.bitstring(")")])],
        );
      });
    });

    // Client-only: the server has no query terms, only their structs.
    it("refuses query terms with their structs in the error", () => {
      withQueryTermFixture(({struct, term}) => {
        const opts = inspectOptsFixture();
        const boxedArgs = [struct, opts];

        const colorDocArgs = [Type.bitstring("~r/a/"), atom("regex"), struct];

        assertTermRefused("Inspect.Regex", inspect, [term, opts], {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Regex.inspect/2",
            boxedArgs,
          ),
          frames: [
            ["Inspect.Regex", "inspect", boxedArgs],
            ["my_module", "my_fun", 1],
          ],
        });

        assertTermRefused("Inspect.Regex", inspect, [regexFixture("a"), term], {
          errorType: "FunctionClauseError",
          message: buildFunctionClauseErrorMsg(
            "Inspect.Algebra.color_doc/3",
            colorDocArgs,
          ),
          frames: [
            ["Inspect.Algebra", "color_doc", colorDocArgs],
            ["my_module", "my_fun", 1],
          ],
        });
      });
    });
  });
});
