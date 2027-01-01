import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  defineRuntimeGlobals,
} from "../../support/helpers.mjs";

import Bitstring from "../../../../assets/js/bitstring.mjs";
import * as Elixir_String_Unicode from "../../../../assets/js/elixir/string/unicode.mjs";
import Type from "../../../../assets/js/type.mjs";

defineRuntimeGlobals();

// IMPORTANT!
// Each JavaScript test has a related Elixir consistency test in test/elixir/hologram/ex_js_consistency/elixir/string/unicode_test.exs
// Always update both together. The Elixir tests call String.downcase/2 and String.upcase/2, since
// String.Unicode is a private module. The tests without a related one say so.

describe("Elixir_String_Unicode", () => {
  // No related Elixir test: case_context/1 is a private function, and Elixir has it since 1.20.4.
  describe("case_context/1", () => {
    const assertContext = (codePoint, expected) => {
      assert.deepStrictEqual(
        Elixir_String_Unicode["case_context/1"](Type.integer(codePoint)),
        Type.atom(expected),
      );
    };

    it("cased character", () => {
      assertContext(0x3b1, "cased");
    });

    it("ignorable character", () => {
      assertContext(0x2e, "ignorable");
    });

    it("character that is cased and ignorable", () => {
      assertContext(0x2b0, "ignorable");
    });

    it("other character", () => {
      assertContext(0x20, "other");
    });

    it("cased character added in Unicode 17", () => {
      assertContext(0x16ea0, "cased");
    });

    it("ignorable character added in Unicode 17", () => {
      assertContext(0x1acf, "ignorable");
    });

    it("character that isn't cased since Unicode 17", () => {
      assertContext(0x295, "other");
    });

    it("character that isn't ignorable since Unicode 16", () => {
      assertContext(0x1171e, "other");
    });
  });

  describe("downcase/3", () => {
    const downcase = Elixir_String_Unicode["downcase/3"];

    const assertResult = (mode, string, expected) => {
      const result = downcase(string, Type.list(), Type.atom(mode));

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        Bitstring.toBytes(expected),
      );
    };

    describe("default mode", () => {
      it("ASCII string", () => {
        assertResult(
          "default",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("hologram"),
        );
      });

      it("Unicode string", () => {
        assertResult(
          "default",
          Type.bitstring("ŹRÓDŁO"),
          Type.bitstring("źródło"),
        );
      });

      it("dotted capital I", () => {
        assertResult(
          "default",
          Type.bitstring("İ"),
          Type.bitstring("i\u{307}"),
        );
      });

      it("capital sigma at the end of a word", () => {
        assertResult("default", Type.bitstring("ΑΣ"), Type.bitstring("ασ"));
      });

      it("capital sigmas in words", () => {
        assertResult(
          "default",
          Type.bitstring("ΌΣΟΣ ΣΑΣ Σ"),
          Type.bitstring("όσοσ σασ σ"),
        );
      });

      it("capital sigma before a dot and a letter", () => {
        assertResult("default", Type.bitstring("ΑΣ.Β"), Type.bitstring("ασ.β"));
      });

      it("letters added in Unicode 16 and 17", () => {
        assertResult(
          "default",
          Type.bitstring("\u{1c89}\u{a7cb}\u{a7ce}\u{a7dc}\u{10d50}\u{16eb8}"),
          Type.bitstring("\u{1c8a}\u{264}\u{a7cf}\u{19b}\u{10d70}\u{16ed3}"),
        );
      });

      it("invalid bytes only", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([255, 254]),
          Bitstring.fromBytes([255, 254]),
        );
      });

      it("invalid byte between text", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([32, 65, 98, 0xc3, 0x89, 255, 67, 100, 32]),
          Bitstring.fromBytes([32, 97, 98, 0xc3, 0xa9, 255, 99, 100, 32]),
        );
      });

      it("invalid 1-byte casing prefix swallows the next byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xc3, 65, 66]),
          Bitstring.fromBytes([0xc3, 65, 98]),
        );
      });

      it("invalid 1-byte casing prefix swallows a lead byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xc3, 0xc3, 0x89]),
          Bitstring.fromBytes([0xc3, 0xc3, 0x89]),
        );
      });

      it("invalid 2-byte casing prefix swallows the next byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xe1, 0xb8, 65]),
          Bitstring.fromBytes([0xe1, 0xb8, 65]),
        );
      });

      it("invalid 3-byte casing prefix swallows the next byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xf0, 0x90, 0x90, 65]),
          Bitstring.fromBytes([0xf0, 0x90, 0x90, 65]),
        );
      });

      it("invalid lead byte that isn't a casing prefix", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xdc, 65]),
          Bitstring.fromBytes([0xdc, 97]),
        );
      });

      it("invalid casing prefix at the end", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([65, 0xc3]),
          Bitstring.fromBytes([97, 0xc3]),
        );
      });

      it("invalid upcase-only casing prefix", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xca, 65, 66]),
          Bitstring.fromBytes([0xca, 97, 98]),
        );
      });
    });

    describe("greek mode", () => {
      it("ASCII string", () => {
        assertResult(
          "greek",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("hologram"),
        );
      });

      it("capital sigma at the end of a word", () => {
        assertResult("greek", Type.bitstring("ΑΣ"), Type.bitstring("ας"));
      });

      it("capital sigmas in words", () => {
        assertResult(
          "greek",
          Type.bitstring("ΌΣΟΣ ΣΑΣ Σ"),
          Type.bitstring("όσος σας σ"),
        );
      });

      it("capital sigma before a dot and a letter", () => {
        assertResult("greek", Type.bitstring("ΑΣ.Β"), Type.bitstring("ασ.β"));
      });

      it("capital sigma before a dot", () => {
        assertResult("greek", Type.bitstring("ΑΣ."), Type.bitstring("ας."));
      });

      it("capital sigma after a letter written in 4 bytes", () => {
        assertResult(
          "greek",
          Type.bitstring("\u{10400}Σ"),
          Type.bitstring("\u{10428}ς"),
        );
      });

      it("capital sigma next to an invalid byte", () => {
        assertResult(
          "greek",
          Bitstring.fromBytes([0xce, 0x91, 0xce, 0xa3, 255, 0xce, 0xa3]),
          Bitstring.fromBytes([0xce, 0xb1, 0xcf, 0x82, 255, 0xcf, 0x83]),
        );
      });
    });

    describe("turkic mode", () => {
      it("ASCII string", () => {
        assertResult(
          "turkic",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("hologram"),
        );
      });

      it("capital I", () => {
        assertResult("turkic", Type.bitstring("I"), Type.bitstring("ı"));
      });

      it("dotted capital I", () => {
        assertResult("turkic", Type.bitstring("İ"), Type.bitstring("i"));
      });

      it("capital I with a combining dot", () => {
        assertResult("turkic", Type.bitstring("I\u{307}"), Type.bitstring("i"));
      });

      it("capital sigma at the end of a word", () => {
        assertResult("turkic", Type.bitstring("ΑΣ"), Type.bitstring("ασ"));
      });

      it("invalid byte between text", () => {
        assertResult(
          "turkic",
          Bitstring.fromBytes([73, 255, 73]),
          Bitstring.fromBytes([0xc4, 0xb1, 255, 0xc4, 0xb1]),
        );
      });
    });

    // The rest have no related Elixir test: String gives an empty list and a binary.
    it("puts the reversed list in front of the result", () => {
      const acc = Type.list([Type.bitstring("X"), Type.integer(89)]);
      const result = downcase(Type.bitstring("AΣ"), acc, Type.atom("default"));

      assert.equal(Bitstring.toText(result), "YXaσ");
    });

    it("raises FunctionClauseError if the first arg is not a binary", () => {
      const args = [Type.atom("abc"), Type.list(), Type.atom("default")];

      assertBoxedError(
        () => downcase(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.Unicode.downcase/3", args),
      );
    });
  });

  describe("upcase/3", () => {
    const upcase = Elixir_String_Unicode["upcase/3"];

    const assertResult = (mode, string, expected) => {
      const result = upcase(string, Type.list(), Type.atom(mode));

      assert.deepStrictEqual(
        Bitstring.toBytes(result),
        Bitstring.toBytes(expected),
      );
    };

    describe("default mode", () => {
      it("ASCII string", () => {
        assertResult(
          "default",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("HOLOGRAM"),
        );
      });

      it("Unicode string", () => {
        assertResult(
          "default",
          Type.bitstring("źródło"),
          Type.bitstring("ŹRÓDŁO"),
        );
      });

      it("letter with a longer uppercase", () => {
        assertResult("default", Type.bitstring("ß"), Type.bitstring("SS"));
      });

      it("sigmas", () => {
        assertResult("default", Type.bitstring("σς"), Type.bitstring("ΣΣ"));
      });

      it("letters added in Unicode 16 and 17", () => {
        assertResult(
          "default",
          Type.bitstring("\u{1c8a}\u{264}\u{a7cf}\u{19b}\u{10d70}\u{16ed3}"),
          Type.bitstring("\u{1c89}\u{a7cb}\u{a7ce}\u{a7dc}\u{10d50}\u{16eb8}"),
        );
      });

      it("invalid bytes only", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([255, 254]),
          Bitstring.fromBytes([255, 254]),
        );
      });

      it("invalid byte between text", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([32, 65, 98, 0xc3, 0x89, 255, 67, 100, 32]),
          Bitstring.fromBytes([32, 65, 66, 0xc3, 0x89, 255, 67, 68, 32]),
        );
      });

      it("invalid casing prefix swallows the next byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xc3, 97, 98]),
          Bitstring.fromBytes([0xc3, 97, 66]),
        );
      });

      it("invalid upcase-only casing prefix swallows the next byte", () => {
        assertResult(
          "default",
          Bitstring.fromBytes([0xca, 97, 98]),
          Bitstring.fromBytes([0xca, 97, 66]),
        );
      });
    });

    describe("greek mode", () => {
      it("ASCII string", () => {
        assertResult(
          "greek",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("HOLOGRAM"),
        );
      });

      it("sigmas", () => {
        assertResult("greek", Type.bitstring("σς"), Type.bitstring("ΣΣ"));
      });
    });

    describe("turkic mode", () => {
      it("ASCII string", () => {
        assertResult(
          "turkic",
          Type.bitstring("HoLoGrAm"),
          Type.bitstring("HOLOGRAM"),
        );
      });

      it("small i", () => {
        assertResult("turkic", Type.bitstring("i"), Type.bitstring("İ"));
      });

      it("dotless small i", () => {
        assertResult("turkic", Type.bitstring("ı"), Type.bitstring("I"));
      });

      it("invalid byte between text", () => {
        assertResult(
          "turkic",
          Bitstring.fromBytes([105, 255, 105]),
          Bitstring.fromBytes([0xc4, 0xb0, 255, 0xc4, 0xb0]),
        );
      });
    });

    // The rest have no related Elixir test: String gives an empty list and a binary.
    it("puts the reversed list in front of the result", () => {
      const acc = Type.list([Type.bitstring("X"), Type.integer(89)]);
      const result = upcase(Type.bitstring("ab"), acc, Type.atom("default"));

      assert.equal(Bitstring.toText(result), "YXAB");
    });

    it("raises FunctionClauseError if the first arg is not a binary", () => {
      const args = [Type.atom("abc"), Type.list(), Type.atom("default")];

      assertBoxedError(
        () => upcase(...args),
        "FunctionClauseError",
        buildFunctionClauseErrorMsg("String.Unicode.upcase/3", args),
      );
    });
  });
});
