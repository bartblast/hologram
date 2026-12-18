"use strict";

import {
  assert,
  contextFixture,
  defineRuntimeGlobals,
  nativeRecordFixture,
} from "./support/helpers.mjs";

import Bitstring from "../../assets/js/bitstring.mjs";
import ErlangTermPrinter from "../../assets/js/erlang_term_printer.mjs";
import HologramInterpreterError from "../../assets/js/errors/interpreter_error.mjs";
import Interpreter from "../../assets/js/interpreter.mjs";
import NodeTable from "../../assets/js/erts/node_table.mjs";
import Type from "../../assets/js/type.mjs";

defineRuntimeGlobals();

// Unless a test says otherwise, every expected string is what Elixir 1.20 on OTP 29 prints for the
// same term: inspect(record), which is :io_lib.format("~p", [record]).
describe("ErlangTermPrinter", () => {
  describe("print()", () => {
    // Prints #nr:point{x = <value>,y = 0} and returns what it prints for the value.
    const printValue = (value) => {
      const result = ErlangTermPrinter.print(
        nativeRecordFixture([value, Type.integer(0)]),
      );

      assert.isTrue(result.startsWith("#nr:point{x = "), result);
      assert.isTrue(result.endsWith(",y = 0}"), result);

      return result.slice("#nr:point{x = ".length, -",y = 0}".length);
    };

    describe("native record", () => {
      it("field values", () => {
        const record = nativeRecordFixture([
          Type.integer(1),
          Type.bitstring("a"),
        ]);

        assert.equal(
          ErlangTermPrinter.print(record),
          '#nr:point{x = 1,y = <<"a">>}',
        );
      });

      it("module, name and field names that need quotes", () => {
        const record = nativeRecordFixture([Type.integer(1)], {
          module: "Elixir.Foo",
          name: "my rec",
          fieldNames: ["a b"],
        });

        assert.equal(
          ErlangTermPrinter.print(record),
          "#'Elixir.Foo':'my rec'{'a b' = 1}",
        );
      });

      it("no fields", () => {
        const record = nativeRecordFixture([], {
          module: "Elixir.Foo",
          name: "bar",
          fieldNames: [],
        });

        assert.equal(ErlangTermPrinter.print(record), "#'Elixir.Foo':bar{}");
      });

      it("nested", () => {
        const record = nativeRecordFixture([
          nativeRecordFixture([Type.integer(1), Type.integer(2)]),
          Type.keywordList([[Type.atom("a"), Type.integer(1)]]),
        ]);

        assert.equal(
          ErlangTermPrinter.print(record),
          "#nr:point{x = #nr:point{x = 1,y = 2},y = [{a,1}]}",
        );
      });

      it("a tuple of mixed terms", () => {
        const record = nativeRecordFixture([
          Type.bitstring("ab"),
          Type.tuple([
            Type.atom("a"),
            Type.bitstring("b"),
            Type.float(1.5e20),
            Type.float(-0.0),
            Type.alias("Foo"),
            Type.improperList([Type.integer(1), Type.integer(2)]),
            Bitstring.fromBytes([0x20], 3),
            Type.map([[Type.atom("b"), Type.list([Type.integer(1)])]]),
          ]),
        ]);

        assert.equal(
          ErlangTermPrinter.print(record),
          '#nr:point{x = <<"ab">>,\n' +
            "          y = {a,<<\"b\">>,1.5e20,-0.0,'Elixir.Foo',[1|2],<<1:3>>,#{b => [1]}}}",
        );
      });
    });

    describe("line breaks", () => {
      const ints = (from, to) =>
        Array.from({length: to - from + 1}, (_, index) =>
          Type.integer(from + index),
        );

      const text = (char, count) => Type.bitstring(char.repeat(count));

      const print = (values, options) =>
        ErlangTermPrinter.print(nativeRecordFixture(values, options));

      it("78 chars, on one line", () => {
        assert.equal(
          print([text("a", 30), text("b", 16)]),
          '#nr:point{x = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,y = <<"bbbbbbbbbbbbbbbb">>}',
        );
      });

      it("79 chars", () => {
        assert.equal(
          print([text("a", 30), text("b", 17)]),
          '#nr:point{x = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
            '          y = <<"bbbbbbbbbbbbbbbbb">>}',
        );
      });

      it("long binary", () => {
        const bytes = Array.from({length: 40}, () => [1, 200]).flat();

        assert.equal(
          print([Bitstring.fromBytes(bytes), Type.integer(1)]),
          "#nr:point{x = <<1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,\n" +
            "                200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,\n" +
            "                200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,\n" +
            "                200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200,1,200>>,\n" +
            "          y = 1}",
        );
      });

      it("long list", () => {
        assert.equal(
          print([Type.list(ints(1000, 1030)), Type.integer(2)]),
          "#nr:point{x = [1000,1001,1002,1003,1004,1005,1006,1007,1008,1009,1010,1011,\n" +
            "               1012,1013,1014,1015,1016,1017,1018,1019,1020,1021,1022,1023,\n" +
            "               1024,1025,1026,1027,1028,1029,1030],\n" +
            "          y = 2}",
        );
      });

      it("improper list with a tail that breaks", () => {
        const list = Type.improperList([
          ...ints(1, 2),
          Type.tuple([text("a", 40), text("b", 40)]),
        ]);

        assert.equal(
          print([list, Type.integer(0)]),
          "#nr:point{x = [1,2|\n" +
            '               {<<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
            '                <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb">>}],\n' +
            "          y = 0}",
        );
      });

      it("tuple", () => {
        const tuple = Type.tuple(
          ints(1, 14).map((int) =>
            Type.integer(Type.integerToNumber(int) * 1000),
          ),
        );

        assert.equal(
          print([tuple, Type.integer(0)]),
          "#nr:point{x = {1000,2000,3000,4000,5000,6000,7000,8000,9000,10000,11000,12000,\n" +
            "               13000,14000},\n" +
            "          y = 0}",
        );
      });

      it("tuple tagged with an atom", () => {
        const tuple = Type.tuple([
          Type.atom("error"),
          text("a", 40),
          text("b", 40),
        ]);

        assert.equal(
          print([tuple, Type.integer(0)]),
          '#nr:point{x = {error,<<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
            '                     <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb">>},\n' +
            "          y = 0}",
        );
      });

      it("map", () => {
        const map = Type.map([
          [Type.integer(1), text("a", 40)],
          [Type.integer(2), text("b", 40)],
        ]);

        assert.equal(
          print([map, Type.integer(0)]),
          '#nr:point{x = #{1 => <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
            '                2 => <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb">>},\n' +
            "          y = 0}",
        );
      });

      it("map pair whose value goes on the next line", () => {
        const map = Type.map([
          [Type.tuple([text("k", 50)]), Type.tuple([text("v", 50)])],
        ]);

        assert.equal(
          print([map, Type.integer(0)]),
          '#nr:point{x = #{{<<"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk">>} =>\n' +
            '                    {<<"vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv">>}},\n' +
            "          y = 0}",
        );
      });

      it("nested records", () => {
        const record = nativeRecordFixture([text("a", 30), text("b", 30)]);

        assert.equal(
          print([record, nativeRecordFixture()]),
          '#nr:point{x = #nr:point{x = <<"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa">>,\n' +
            '                        y = <<"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbb">>},\n' +
            "          y = #nr:point{x = 1,y = 2}}",
        );
      });

      // The fields go on their own lines once their indent would pass the tag indent of 4.
      it("long names", () => {
        assert.equal(
          print([Type.list(ints(1, 40))], {
            module: "Elixir.My.Application.Records",
            name: "a_rather_long_record_name",
            fieldNames: ["a_very_long_field_name_that_goes_on"],
          }),
          "#'Elixir.My.Application.Records':a_rather_long_record_name{\n" +
            "    a_very_long_field_name_that_goes_on =\n" +
            "        [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,\n" +
            "         27,28,29,30,31,32,33,34,35,36,37,38,39,40]}",
        );
      });

      // Six levels in, no tag indent keeps every line in reach, so the indent falls back to 1.
      it("deep nesting", () => {
        const options = {name: "a_rather_long_record_name"};

        const record = [1, 2, 3, 4, 5, 6].reduce(
          (inner, level) =>
            nativeRecordFixture([inner, text("y", 10 * (level % 3))], options),
          Type.integer(1),
        );

        assert.equal(
          ErlangTermPrinter.print(record),
          "#nr:a_rather_long_record_name{\n" +
            " x =\n" +
            "  #nr:a_rather_long_record_name{\n" +
            "   x =\n" +
            "    #nr:a_rather_long_record_name{\n" +
            "     x =\n" +
            "      #nr:a_rather_long_record_name{\n" +
            "       x =\n" +
            "        #nr:a_rather_long_record_name{\n" +
            '         x = #nr:a_rather_long_record_name{x = 1,y = <<"yyyyyyyyyy">>},\n' +
            '         y = <<"yyyyyyyyyyyyyyyyyyyy">>},\n' +
            "       y = <<>>},\n" +
            '     y = <<"yyyyyyyyyy">>},\n' +
            '   y = <<"yyyyyyyyyyyyyyyyyyyy">>},\n' +
            " y = <<>>}",
        );
      });

      describe("100,000 items, without running out of stack", () => {
        // The first two and last two lines, and the line count.
        const assertLines = (result, first, last, count) => {
          const lines = result.split("\n");

          assert.deepStrictEqual(lines.slice(0, 2), first);
          assert.deepStrictEqual(lines.slice(-2), last);
          assert.equal(lines.length, count);
        };

        it("list", () => {
          assertLines(
            print([Type.list(ints(1, 100_000)), Type.integer(0)]),
            [
              "#nr:point{x = [1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,",
              "               25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,",
            ],
            [
              "               99994,99995,99996,99997,99998,99999,100000],",
              "          y = 0}",
            ],
            9816,
          );
        });

        it("tuple", () => {
          assertLines(
            print([Type.tuple(ints(1, 100_000)), Type.integer(0)]),
            [
              "#nr:point{x = {1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,",
              "               25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,",
            ],
            [
              "               99994,99995,99996,99997,99998,99999,100000},",
              "          y = 0}",
            ],
            9816,
          );
        });

        // A map this big prints in the BEAM's hash order, so these lines aren't checked against the
        // BEAM's output. Its first 32 keys print the same as the BEAM prints a map of only those.
        it("map", () => {
          const map = Type.map(ints(1, 100_000).map((key) => [key, key]));

          assertLines(
            print([map, Type.integer(0)]),
            [
              "#nr:point{x = #{1 => 1,2 => 2,3 => 3,4 => 4,5 => 5,6 => 6,7 => 7,8 => 8,",
              "                9 => 9,10 => 10,11 => 11,12 => 12,13 => 13,14 => 14,15 => 15,",
            ],
            ["                100000 => 100000},", "          y = 0}"],
            24948,
          );
        });
      });
    });

    describe("atom", () => {
      const cases = [
        ["aB", "aB"],
        ["a@b_1", "a@b_1"],
        ["true", "true"],
        ["nil", "nil"],
        ["Elixir.Foo", "'Elixir.Foo'"],
        ["a b", "'a b'"],
        ["A", "'A'"],
        ["_", "'_'"],
        ["1a", "'1a'"],
        ["", "''"],
        ["andalso", "'andalso'"],
        ["maybe", "'maybe'"],
        ["else", "'else'"],
        ["a\nb", "'a\\nb'"],
        ["a\tb", "'a\\tb'"],
        ["a\x7fb", "'a\\db'"],
        ["a\x01b", "'a\\001b'"],
        ["it's", "'it\\'s'"],
        ["a\\b", "'a\\\\b'"],
        ["ł", "'\\x{142}'"],
        ["😀a", "'\\x{1F600}a'"],
      ];

      for (const [name, expected] of cases) {
        it(JSON.stringify(name), () => {
          assert.equal(printValue(Type.atom(name)), expected);
        });
      }

      // The BEAM writes these chars as single bytes, which aren't valid UTF-8 there.
      it("latin1 letters, not checked against the BEAM's output", () => {
        assert.equal(printValue(Type.atom("ßa")), "ßa");
        assert.equal(printValue(Type.atom("aÀ")), "aÀ");
        assert.equal(printValue(Type.atom("a÷")), "'a÷'");
        assert.equal(printValue(Type.atom("a×b")), "'a×b'");
      });
    });

    describe("bitstring", () => {
      const cases = [
        ["empty", Bitstring.fromBytes([]), "<<>>"],
        ["escapes", Type.bitstring('a\nb\t"\\'), '<<"a\\nb\\t\\"\\\\">>'],
        ["more escapes", Type.bitstring("\v\f\b\x1b"), '<<"\\v\\f\\b\\e">>'],
        ["UTF-8 text", Type.bitstring("é"), '<<"é">>'],
        ["U+FEFF inside text", Type.bitstring("a\uFEFFb"), '<<"a\uFEFFb">>'],
        [
          "latin1 bytes that are UTF-8",
          Bitstring.fromBytes([200, 160]),
          '<<"Ƞ">>',
        ],
        ["byte 127", Bitstring.fromBytes([127]), "<<127>>"],
        ["control byte", Bitstring.fromBytes([1]), "<<1>>"],
        ["bell byte", Bitstring.fromBytes([7]), "<<7>>"],
        ["zero byte after text", Bitstring.fromBytes([97, 0]), "<<97,0>>"],
        ["bytes 128 and 159", Bitstring.fromBytes([128, 159]), "<<128,159>>"],
        ["one bit", Bitstring.fromBytes([0x80], 1), "<<1:1>>"],
        ["bytes and bits", Bitstring.fromBytes([1, 2, 0x30], 4), "<<1,2,3:4>>"],
        [
          "text and bits",
          Bitstring.fromBytes([97, 98, 0x30], 4),
          "<<97,98,3:4>>",
        ],
      ];

      for (const [label, value, expected] of cases) {
        it(label, () => {
          assert.equal(printValue(value), expected);
        });
      }
    });

    describe("float", () => {
      const cases = [
        [1.0, "1.0"],
        [1.5e20, "1.5e20"],
        [-0.0, "-0.0"],
        [0.1, "0.1"],
        [1.0e15, "1.0e15"],
        [1.0e16, "1.0e16"],
        [123456789.0, "123456789.0"],
        [1.0e-10, "1.0e-10"],
        [2.5e-5, "2.5e-5"],
        [-1.0e-5, "-1.0e-5"],
        [1.0e300, "1.0e300"],
        [Number.MIN_VALUE, "5.0e-324"],
      ];

      for (const [value, expected] of cases) {
        it(expected, () => {
          assert.equal(printValue(Type.float(value)), expected);
        });
      }
    });

    describe("integer", () => {
      it("negative", () => {
        assert.equal(printValue(Type.integer(-1)), "-1");
      });

      it("big", () => {
        assert.equal(
          printValue(Type.integer(123456789012345678901234567890n)),
          "123456789012345678901234567890",
        );
      });
    });

    describe("list", () => {
      const ints = (...values) => values.map((value) => Type.integer(value));

      const cases = [
        ["empty", Type.list(), "[]"],
        ["char list", Type.charlist("a\nb"), '"a\\nb"'],
        [
          "escapes",
          Type.charlist("\t\n\v\f\r\b\x1b"),
          '"\\t\\n\\v\\f\\r\\b\\e"',
        ],
        ["bell", Type.list(ints(7)), "[7]"],
        ["127", Type.list(ints(127)), "[127]"],
        ["128", Type.list(ints(128)), "[128]"],
        ["256", Type.list(ints(256)), "[256]"],
        ["zero", Type.list(ints(0)), "[0]"],
        ["zero after a char", Type.list(ints(97, 0)), "[97,0]"],
        ["improper", Type.improperList(ints(1, 2)), "[1|2]"],
        [
          "improper with an atom tail",
          Type.improperList([...ints(1, 2), Type.atom("a")]),
          "[1,2|a]",
        ],
        [
          "chars with an atom tail",
          Type.improperList([...ints(97), Type.atom("b")]),
          "[97|b]",
        ],
        [
          "improper with a binary tail",
          Type.improperList([...ints(1, 2), Type.bitstring("ab")]),
          '[1,2|<<"ab">>]',
        ],
        [
          "char lists",
          Type.list([Type.charlist("ab"), Type.charlist("cd")]),
          '["ab","cd"]',
        ],
        [
          "char list head with an integer",
          Type.list([Type.charlist("a"), Type.integer(98)]),
          '["a",98]',
        ],
      ];

      for (const [label, value, expected] of cases) {
        it(label, () => {
          assert.equal(printValue(value), expected);
        });
      }
    });

    describe("map", () => {
      it("empty", () => {
        assert.equal(printValue(Type.map()), "#{}");
      });

      it("keys of different types", () => {
        const map = Type.map([
          [Type.bitstring("a"), Type.atom("b")],
          [Type.tuple([Type.integer(1)]), Type.list([Type.integer(1)])],
          [Type.integer(1), Type.integer(2)],
        ]);

        assert.equal(printValue(map), '#{1 => 2,{1} => [1],<<"a">> => b}');
      });

      it("integer key before float key", () => {
        const map = Type.map([
          [Type.float(2.0), Type.integer(1)],
          [Type.integer(1), Type.integer(2)],
        ]);

        assert.equal(printValue(map), "#{1 => 2,2.0 => 1}");
      });
    });

    describe("tuple", () => {
      it("empty", () => {
        assert.equal(printValue(Type.tuple()), "{}");
      });

      it("one item", () => {
        assert.equal(printValue(Type.tuple([Type.integer(1)])), "{1}");
      });
    });

    // The BEAM prints these from parts the client doesn't all have, so these check the form only.
    describe("pid, port, reference and fun, not checked against the BEAM's output", () => {
      it("pid", () => {
        assert.equal(
          printValue(Type.pid(NodeTable.CLIENT_NODE, [94, 0, 0])),
          "<0.94.0>",
        );
      });

      it("port", () => {
        assert.equal(
          printValue(Type.port(NodeTable.CLIENT_NODE, [5, 0])),
          "#Port<0.5>",
        );
      });

      it("reference", () => {
        assert.equal(
          printValue(Type.reference(NodeTable.CLIENT_NODE, 0, [3, 2, 1])),
          "#Ref<0.1.2.3>",
        );
      });

      it("capture of an Elixir function", () => {
        const fun = Type.functionCapture(
          "Enum",
          "map",
          2,
          [],
          contextFixture(),
        );

        assert.equal(printValue(fun), "fun 'Elixir.Enum':map/2");
      });

      it("capture of an Erlang function", () => {
        const fun = Type.functionCapture(
          ":lists",
          "map",
          2,
          [],
          contextFixture(),
        );

        assert.equal(printValue(fun), "fun lists:map/2");
      });

      it("capture of an operator", () => {
        const fun = Type.functionCapture(
          ":erlang",
          "+",
          2,
          [],
          contextFixture(),
        );

        assert.equal(printValue(fun), "fun erlang:'+'/2");
      });

      it("anonymous function", () => {
        const fun = Type.anonymousFunction(1, [], contextFixture());

        assert.equal(
          printValue(fun),
          `#Fun<Elixir.MyModule.${fun.uniq}.${fun.uniq}>`,
        );
      });

      // Written byte by byte, "Ã©" would be the UTF-8 for "é".
      it("anonymous function in a module whose name has latin1 letters", () => {
        const fun = Type.anonymousFunction(
          1,
          [],
          contextFixture({module: "Ã©"}),
        );

        assert.equal(
          printValue(fun),
          `#Fun<Elixir.Ã©.${fun.uniq}.${fun.uniq}>`,
        );
      });

      it("compiled fun", () => {
        const fun = Type.compiledFunction(
          Type.atom("u"),
          "-a/1-fun-0-",
          1,
          0,
          111932525,
          [],
          (x) => x,
        );

        assert.equal(printValue(fun), "#Fun<u.0.111932525>");
      });

      it("compiled fun in an Elixir module", () => {
        const fun = Type.compiledFunction(
          Type.alias("MyModule"),
          "-my_fun/1-fun-2-",
          1,
          2,
          123,
          [],
          (x) => x,
        );

        assert.equal(printValue(fun), "#Fun<Elixir.MyModule.2.123>");
      });

      it("compiled fun decoded with an old index other than its index", () => {
        const fun = Type.compiledFunction(
          Type.atom("m_x"),
          null,
          0,
          3,
          5,
          [],
          Interpreter.PENDING_LAMBDA,
          null,
          1,
        );

        assert.equal(printValue(fun), "#Fun<m_x.1.5>");
      });

      it("anonymous function with no module", () => {
        const fun = Type.anonymousFunction(
          1,
          [],
          contextFixture({module: null}),
        );

        assert.equal(printValue(fun), `#Fun<erl_eval.${fun.uniq}.${fun.uniq}>`);
      });
    });

    it("a value that isn't a term", () => {
      assert.throws(
        () => printValue({}),
        HologramInterpreterError,
        "can't print a value that isn't a term in Erlang syntax: [object Object]",
      );
    });
  });
});
