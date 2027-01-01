"use strict";

import {
  assert,
  contextFixture,
  DEEP_NESTING,
  deepTermFixture,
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

      describe("nested terms that just don't fit on their line", () => {
        const int = Type.integer;
        const longAtom = Type.atom("a_rather_long_atom_name_for_a_tag");

        const printAsX = (term) => print([term, int(0)], {name: "p"});

        it("record in a map value", () => {
          const map = Type.map([
            [
              int(530),
              nativeRecordFixture([
                nativeRecordFixture([text("k", 16), int(103)]),
                Type.map([[int(230), int(102)]]),
              ]),
            ],
          ]);

          assert.equal(
            print([map, int(0)]),
            "#nr:point{\n" +
              "    x = #{530 =>\n" +
              "              #nr:point{\n" +
              '                  x = #nr:point{x = <<"kkkkkkkkkkkkkkkk">>,y = 103},\n' +
              "                  y = #{230 => 102}}},\n" +
              "    y = 0}",
          );
        });

        it("record in a map key", () => {
          const map = Type.map([
            [nativeRecordFixture([text("k", 26), int(165)]), int(402)],
          ]);

          assert.equal(
            print([Type.list([Type.tuple([Type.atom("tag"), map])]), int(0)]),
            '#nr:point{x = [{tag,#{#nr:point{x = <<"kkkkkkkkkkkkkkkkkkkkkkkkkk">>,\n' +
              "                                y = 165} =>\n" +
              "                          402}}],\n" +
              "          y = 0}",
          );
        });

        it("closing brackets after a map value", () => {
          const map = Type.map([
            [
              int(83),
              nativeRecordFixture([
                int(908),
                nativeRecordFixture([int(34), text("k", 7)]),
              ]),
            ],
          ]);

          assert.equal(
            print([map, int(0)]),
            "#nr:point{x = #{83 =>\n" +
              "                    #nr:point{x = 908,\n" +
              '                              y = #nr:point{x = 34,y = <<"kkkkkkk">>}}},\n' +
              "          y = 0}",
          );
        });

        it("closing brackets after a field value", () => {
          const record = nativeRecordFixture([
            int(20),
            nativeRecordFixture([text("k", 33), int(599)]),
          ]);

          assert.equal(
            print([record, int(0)]),
            "#nr:point{\n" +
              "    x = #nr:point{\n" +
              "            x = 20,\n" +
              "            y = #nr:point{\n" +
              '                    x = <<"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk">>,y = 599}},\n' +
              "    y = 0}",
          );
        });

        it("closing brackets after an improper list's tail", () => {
          const list = Type.improperList([
            int(608),
            Type.tuple([nativeRecordFixture([int(633), text("k", 32)])]),
          ]);

          assert.equal(
            print([list, int(0)]),
            "#nr:point{x = [608|\n" +
              "               {#nr:point{x = 633,\n" +
              '                          y = <<"kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk">>}}],\n' +
              "          y = 0}",
          );
        });

        it("tuple in a tuple in a map key", () => {
          const term = Type.list([
            Type.map([
              [
                Type.tuple([
                  Type.atom("b"),
                  Type.tuple([Type.atom("tag")]),
                  Type.tuple([longAtom, Type.atom("tag"), text("k", 15)]),
                ]),
                int(440),
              ],
            ]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              "    x = [#{{b,{tag},\n" +
              '              {a_rather_long_atom_name_for_a_tag,tag,<<"kkkkkkkkkkkkkkk">>}} =>\n' +
              "               440}],\n" +
              "    y = 0}",
          );
        });

        it("tuple in a map value, after a key that fits", () => {
          const term = Type.list([
            Type.map([
              [
                Type.tuple([Type.atom("b"), text("k", 9), Type.atom("tag")]),
                Type.tuple([longAtom, text("k", 1), text("k", 11)]),
              ],
            ]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              '    x = [#{{b,<<"kkkkkkkkk">>,tag} =>\n' +
              '               {a_rather_long_atom_name_for_a_tag,<<"k">>,<<"kkkkkkkkkkk">>}}],\n' +
              "    y = 0}",
          );
        });

        it("closing brackets after a tuple in a field value", () => {
          const term = Type.tuple([
            Type.atom("a"),
            nativeRecordFixture(
              [
                Type.tuple([
                  Type.atom("a_long_atom_name"),
                  Type.list([Type.list([text("k", 13), Type.atom("tag")])]),
                  nativeRecordFixture([], {name: "p", fieldNames: []}),
                ]),
              ],
              {name: "p", fieldNames: ["x"]},
            ),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              '    x = {a,#nr:p{x = {a_long_atom_name,[[<<"kkkkkkkkkkkkk">>,tag]],#nr:p{}}}},\n' +
              "    y = 0}",
          );
        });

        it("closing brackets after a tuple in a tuple", () => {
          const term = Type.tuple([
            Type.atom("é"),
            Type.tuple([longAtom, Type.tuple([Type.tuple([text("k", 19)])])]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              '    x = {é,{a_rather_long_atom_name_for_a_tag,{{<<"kkkkkkkkkkkkkkkkkkk">>}}}},\n' +
              "    y = 0}",
          );
        });

        it("closing brackets after a tuple in an improper list's tail", () => {
          const term = Type.improperList([
            nativeRecordFixture([], {name: "q r", fieldNames: []}),
            text("k", 3),
            Type.tuple([
              Type.tuple([
                Type.atom("Elixir.Foo.Bar"),
                text("k", 2),
                text("k", 22),
              ]),
            ]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              "    x = [#nr:'q r'{},\n" +
              '         <<"kkk">>|\n' +
              '         {{\'Elixir.Foo.Bar\',<<"kk">>,<<"kkkkkkkkkkkkkkkkkkkkkk">>}}],\n' +
              "    y = 0}",
          );
        });

        it("improper list's tail after items on one line", () => {
          const term = Type.improperList([
            Type.tuple([int(299)]),
            Type.tuple([text("k", 27)]),
            Type.tuple([Type.tuple([Type.atom("my atom"), text("k", 8)])]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              ' x = [{299},{<<"kkkkkkkkkkkkkkkkkkkkkkkkkkk">>}|{{\'my atom\',<<"kkkkkkkk">>}}],\n' +
              " y = 0}",
          );
        });

        it("improper list's tail after items on their own lines", () => {
          const term = Type.improperList([
            Type.tuple([text("k", 8)]),
            Type.list([text("k", 6), int(19)]),
            Type.tuple([Type.tuple([longAtom, int(551)])]),
          ]);

          assert.equal(
            printAsX(term),
            "#nr:p{\n" +
              " x =\n" +
              '  [{<<"kkkkkkkk">>},\n' +
              '   [<<"kkkkkk">>,19]|\n' +
              "   {{a_rather_long_atom_name_for_a_tag,551}}],\n" +
              " y = 0}",
          );
        });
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

    // Each text was checked against the BEAM's at 100, 101, 250 and 1,000 levels.
    describe("deeply nested terms", () => {
      const one = Type.integer(1);
      const spaces = (count) => " ".repeat(count);

      // Each shape wraps a term and gives the text before and after the term's own, for a wrapper
      // that starts at the given indent, and how much further in the nested term starts. A map value
      // on a new line is indented by mapValueIndent.
      const shapes = {
        improperList: {
          wrap: (term) => Type.improperList([term, one]),
          layOut: (indent) => ["[", `|\n${spaces(indent + 1)}1]`, 1],
        },
        improperListTail: {
          wrap: (term) => Type.improperList([one, Type.tuple([term])]),
          layOut: (indent) => [`[1|\n${spaces(indent + 1)}{`, "}]", 2],
        },
        list: {
          wrap: (term) => Type.list([term]),
          layOut: () => ["[", "]", 1],
        },
        mapKey: {
          wrap: (term) => Type.map([[term, one]]),
          layOut: (indent, mapValueIndent) => [
            "#{",
            ` =>\n${spaces(indent + 2 + mapValueIndent)}1}`,
            2,
          ],
        },
        mapValue: {
          wrap: (term) => Type.map([[Type.atom("a"), term]]),
          layOut: (indent, mapValueIndent) => [
            `#{a =>\n${spaces(indent + 2 + mapValueIndent)}`,
            "}",
            2 + mapValueIndent,
          ],
        },
        nativeRecord: {
          wrap: (term) => nativeRecordFixture([term], {fieldNames: ["x"]}),
          layOut: (indent) => [
            `#nr:point{\n${spaces(indent + 1)}x =\n${spaces(indent + 2)}`,
            "}",
            2,
          ],
        },
        taggedTuple: {
          wrap: (term) => Type.tuple([Type.atom("a"), term]),
          layOut: (indent) => [`{a,\n${spaces(indent + 1)}`, "}", 1],
        },
        tuple: {
          wrap: (term) => Type.tuple([term]),
          layOut: () => ["{", "}", 1],
        },
      };

      // The name, the wrappers, and whether the tag indent falls back to 1, as it does for records
      // and tagged tuples nested this deep.
      const cases = [
        ...Object.entries(shapes).map(([name, shape]) => [
          name,
          [shape],
          name === "nativeRecord" || name === "taggedTuple",
        ]),
        ["mix", Object.values(shapes), true],
      ];

      // Asserts what a record prints with the leaf nested depth levels deep in its first field.
      const assertPrinted = (
        wrappers,
        isTagIndentOne,
        depth,
        leaf = one,
        leafText = "1",
      ) => {
        let term = leaf;

        for (let i = depth - 1; i >= 0; --i) {
          term = wrappers[i % wrappers.length].wrap(term);
        }

        const before = [
          isTagIndentOne ? "#nr:point{\n x =\n  " : "#nr:point{x = ",
        ];
        const after = [
          isTagIndentOne ? ",\n y = 0}" : `,\n${spaces(10)}y = 0}`,
        ];
        let indent = isTagIndentOne ? 2 : 14;

        for (let i = 0; i < depth; ++i) {
          const [textBefore, textAfter, nestedIndent] = wrappers[
            i % wrappers.length
          ].layOut(indent, isTagIndentOne ? 1 : 4);

          before.push(textBefore);
          after.push(textAfter);
          indent += nestedIndent;
        }

        const expected = before.join("") + leafText + after.reverse().join("");

        const result = ErlangTermPrinter.print(
          nativeRecordFixture([term, Type.integer(0)]),
        );

        // Not assert.equal(), as a failure would print both texts
        assert.isTrue(result === expected);
      };

      for (const [name, wrappers, isTagIndentOne] of cases) {
        // The other texts grow with the square of the depth, and would be too long for a JS string
        const depth = ["list", "tuple"].includes(name) ? DEEP_NESTING : 5_000;

        it(`${name}, ${depth} levels`, () => {
          assertPrinted(wrappers, isTagIndentOne, depth);
        });

        it(`${name}, around the 100th level`, () => {
          for (const depth of [98, 99, 100, 101, 102, 200, 201]) {
            assertPrinted(wrappers, isTagIndentOne, depth);
          }
        });
      }

      // Like printValue(), for a value too long to have the next field on its line.
      const printBroken = (value) => {
        const result = ErlangTermPrinter.print(
          nativeRecordFixture([value, Type.integer(0)]),
        );

        const after = `,\n${spaces(10)}y = 0}`;

        assert.isTrue(result.startsWith("#nr:point{x = "), result);
        assert.isTrue(result.endsWith(after), result);

        return result.slice("#nr:point{x = ".length, -after.length);
      };

      it("every kind of term around the 100th level", () => {
        const leaves = [
          [Type.list(), "[]"],
          [Type.tuple([]), "{}"],
          [Type.map(), "#{}"],
          [Type.list([Type.integer(97)]), '"a"'],
          [Type.atom("a"), "a"],
          [Type.bitstring("a"), '<<"a">>'],
          [Type.float(1.5), "1.5"],
          [nativeRecordFixture([], {fieldNames: []}), "#nr:point{}"],
        ];

        for (const [leaf, leafText] of leaves) {
          for (const depth of [98, 99, 100, 199]) {
            assert.equal(
              printBroken(deepTermFixture("tuple", {depth, leaf})),
              "{".repeat(depth) + leafText + "}".repeat(depth),
            );
          }
        }
      });

      it("the same nested term in several places", () => {
        const term = deepTermFixture("tuple", {depth: 250});
        const text = "{".repeat(250) + "1" + "}".repeat(250);

        assert.equal(
          printBroken(Type.tuple([term, term])),
          `{${text},\n${spaces(15)}${text}}`,
        );
      });

      it("a fun doesn't show its env", () => {
        const leaf = deepTermFixture("compiledFun");

        assert.equal(
          printBroken(deepTermFixture("tuple", {depth: 250, leaf})),
          "{".repeat(250) + "#Fun<my_module.0.123>" + "}".repeat(250),
        );
      });

      // The millions of spaces around it must not be decoded one by one.
      it("a char that isn't ASCII", () => {
        assertPrinted(
          [shapes.nativeRecord],
          true,
          5_000,
          Type.bitstring("é"),
          '<<"é">>',
        );
      });

      it("a value that isn't a term", () => {
        assert.throws(
          () =>
            ErlangTermPrinter.print(
              deepTermFixture("tuple", {depth: 250, leaf: null}),
            ),
          HologramInterpreterError,
          "can't print a value that isn't a term in Erlang syntax: null",
        );
      });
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
          printValue(
            Type.pid(NodeTable.CLIENT_NODE, [94, 0, NodeTable.clientCreation]),
          ),
          "<0.94.0>",
        );
      });

      it("port", () => {
        assert.equal(
          printValue(
            Type.port(NodeTable.CLIENT_NODE, [5, NodeTable.clientCreation]),
          ),
          "#Port<0.5>",
        );
      });

      it("reference", () => {
        assert.equal(
          printValue(
            Type.reference(
              NodeTable.CLIENT_NODE,
              NodeTable.clientCreation,
              [3, 2, 1],
            ),
          ),
          "#Ref<0.1.2.3>",
        );
      });

      it("capture of an Elixir function", () => {
        const fun = Type.functionCapture("Enum", "map", 2, contextFixture());

        assert.equal(printValue(fun), "fun 'Elixir.Enum':map/2");
      });

      it("capture of an Erlang function", () => {
        const fun = Type.functionCapture(":lists", "map", 2, contextFixture());

        assert.equal(printValue(fun), "fun lists:map/2");
      });

      it("capture of an operator", () => {
        const fun = Type.functionCapture(":erlang", "+", 2, contextFixture());

        assert.equal(printValue(fun), "fun erlang:'+'/2");
      });

      it("capture with a reserved word in a name", () => {
        const fun = Type.functionCapture(":a", "after", 1, contextFixture());

        assert.equal(printValue(fun), "fun a:after/1");
      });

      it("capture with an at sign in a name", () => {
        const fun = Type.functionCapture(":a@b", "x", 1, contextFixture());

        assert.equal(printValue(fun), "fun 'a@b':x/1");
      });

      it("capture with an escape in a name", () => {
        const fun = Type.functionCapture(":a", "\x1b\n", 1, contextFixture());

        assert.equal(printValue(fun), "fun a:'\\033\\n'/1");
      });

      it("capture with latin1 letters in a name", () => {
        const fun = Type.functionCapture(":é", "x", 1, contextFixture());

        assert.equal(printValue(fun), "fun é:x/1");
      });

      it("capture with a letter past latin1 in a name", () => {
        const fun = Type.functionCapture(":a", "ā", 1, contextFixture());

        assert.equal(printValue(fun), "fun a:'ā'/1");
      });

      // Written byte by byte, "Ã©" would be the UTF-8 for "é".
      it("compiled fun in a module whose name has latin1 letters", () => {
        const fun = Type.compiledFunction(
          Type.alias("Ã©"),
          "-my_fun/1-fun-0-",
          1,
          0,
          123,
          [],
          (x) => x,
        );

        assert.equal(printValue(fun), "#Fun<Elixir.Ã©.0.123>");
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
    });

    it("a value that isn't a term", () => {
      assert.throws(
        () => printValue({}),
        HologramInterpreterError,
        "can't print a value that isn't a term in Erlang syntax: [object Object]",
      );
    });
  });

  // Every expected string is what :io_lib.format(text <> "~p", [term]) prints after the text.
  describe("printAfter()", () => {
    const list = Type.list(
      Array.from({length: 15}, (_item, index) => Type.integer(1000 + index)),
    );

    const oneLine =
      "[1000,1001,1002,1003,1004,1005,1006,1007,1008,1009,1010,1011,1012,1013,1014]";

    it("a term that fits on the line", () => {
      assert.equal(ErlangTermPrinter.printAfter("ab", list), oneLine);
    });

    it("a term that doesn't fit on the rest of the line", () => {
      assert.equal(
        ErlangTermPrinter.printAfter("abc", list),
        "[1000,1001,1002,1003,1004,1005,1006,1007,1008,1009,1010,1011,1012,1013,\n    1014]",
      );
    });

    it("counts the column from the last line break in the text", () => {
      assert.equal(ErlangTermPrinter.printAfter("abc\nab", list), oneLine);
    });

    it("doesn't decode bytes as UTF-8", () => {
      assert.equal(
        ErlangTermPrinter.printAfter("", Type.bitstring("é")),
        '<<"Ã©">>',
      );
    });
  });

  // Every expected string is how OTP 29 prints the atom as the name of a process in
  // :erlang.system_info(:procs).
  describe("printNativeAtom()", () => {
    const testCases = [
      ["abc", "abc"],
      ["fooBar_1", "fooBar_1"],
      ["end", "end"],
      ["élan", "élan"],
      ["ÿ", "ÿ"],
      ["", "''"],
      ["a@b_1", "'a@b_1'"],
      ["A b", "'A b'"],
      ["_a", "'_a'"],
      ["9", "'9'"],
      ["É", "'É'"],
      ["÷a", "'÷a'"],
      ["Elixir.Foo", "'Elixir.Foo'"],
      ["it's", "'it\\'s'"],
      ["a\\b", "'a\\\\b'"],
      ["a\tb", "'a\\tb'"],
      ["new\nline", "'new\\nline'"],
      ["\x01", "'\\001'"],
      ["\x1b", "'\\033'"],
      ["\x7f", "'\x7f'"],
      ["\x85", "'\\205'"],
      ["ał", "'ał'"],
      ["日本", "'日本'"],
    ];

    for (const [name, expected] of testCases) {
      it(JSON.stringify(name), () => {
        assert.equal(ErlangTermPrinter.printNativeAtom(name), expected);
      });
    }
  });

  // Every expected string is what :io_lib.format("~tp", [atom]) prints.
  describe("printAtom()", () => {
    const testCases = [
      ["abc", "abc"],
      ["fooBar_1@x", "fooBar_1@x"],
      ["Foo bar", "'Foo bar'"],
      ["Elixir.Foo", "'Elixir.Foo'"],
      ["", "''"],
      ["and", "'and'"],
      ["it's", "'it\\'s'"],
      ["a\nb", "'a\\nb'"],
      ["élan", "élan"],
      ["zażółć", "'zażółć'"],
      ["😀", "'😀'"],
    ];

    for (const [name, expected] of testCases) {
      it(JSON.stringify(name), () => {
        assert.equal(ErlangTermPrinter.printAtom(Type.atom(name)), expected);
      });
    }
  });
});
