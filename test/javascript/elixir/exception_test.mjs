"use strict";

import {
  assert,
  assertBoxedError,
  buildFunctionClauseErrorMsg,
  clauseFunFixture,
  contextFixture,
  defineRuntimeGlobals,
  sinon,
} from "../support/helpers.mjs";

import {UNICODE_LITERALS} from "../support/unicode_runs.mjs";

import Bitstring from "../../../assets/js/bitstring.mjs";
import Interpreter from "../../../assets/js/interpreter.mjs";
import ERTS from "../../../assets/js/erts.mjs";
import * as Elixir_Exception from "../../../assets/js/elixir/exception.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

// Printing a name that the compiler generated asks the tokenizer about it.
ERTS.unicodeLiterals = UNICODE_LITERALS;

// IMPORTANT!
// Each test here has a related Elixir consistency test in
// test/elixir/hologram/ex_js_consistency/elixir/exception_test.exs.
// Always update both together.
describe("Elixir_Exception", () => {
  describe("format_stacktrace/1", () => {
    const frame = (moduleTerm, functionName, arityOrArgs, location) =>
      Type.tuple([
        moduleTerm,
        Type.atom(functionName),
        arityOrArgs,
        Type.list(location),
      ]);

    const fileEntry = (path) =>
      Type.tuple([Type.atom("file"), Type.charlist(path)]);

    const lineEntry = (line) =>
      Type.tuple([Type.atom("line"), Type.integer(line)]);

    const render = (...frames) =>
      Bitstring.toText(
        Elixir_Exception["format_stacktrace/1"](Type.list(frames)),
      );

    afterEach(() => {
      ERTS.appVersions = new Map();
      ERTS.moduleMetadata = {};
    });

    it("indents each frame and ends the line it is on", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
        frame(Type.alias("MyModule"), "my_other_fun", Type.integer(2), [
          fileEntry("lib/my_module.ex"),
          lineEntry(22),
        ]),
      );

      assert.equal(
        result,
        "    lib/my_module.ex:11: MyModule.my_fun/1\n" +
          "    lib/my_module.ex:22: MyModule.my_other_fun/2\n",
      );
    });

    it("renders a stacktrace carrying no frames as a line of its own", () => {
      assert.equal(render(), "\n");
    });

    // The values differ from the Elixir twin, which shows a module of a real
    // application. The shape being pinned is the same.
    it("names the application a module was compiled into", () => {
      ERTS.moduleMetadata = {MyModule: {app: "my_app"}};
      ERTS.appVersions = new Map([["my_app", Type.charlist("1.2.3")]]);

      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(
        result,
        "    (my_app 1.2.3) lib/my_module.ex:11: MyModule.my_fun/1\n",
      );
    });

    describe("application version", () => {
      const renderWithVersion = (version) => {
        ERTS.moduleMetadata = {MyModule: {app: "my_app"}};
        ERTS.appVersions = new Map([["my_app", version]]);

        return render(
          frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
            fileEntry("lib/my_module.ex"),
            lineEntry(11),
          ]),
        );
      };

      for (const [name, version, expected] of [
        ["empty", Type.list(), "(my_app ) "],
        ["binary", Type.bitstring("1.2.3"), "(my_app) "],
        ["with a quote", Type.charlist('1"2'), '(my_app 1"2) '],
        [
          "nested chardata",
          Type.list([Type.bitstring("1."), Type.charlist("0")]),
          "(my_app 1.0) ",
        ],
      ]) {
        it(name, () => {
          assert.equal(
            renderWithVersion(version),
            `    ${expected}lib/my_module.ex:11: MyModule.my_fun/1\n`,
          );
        });
      }

      // The protocol raises on the server, and is a stand-in here.
      it("list that isn't text", () => {
        const version = Type.list([Type.integer(1), Type.atom("a")]);
        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .returns(Type.bitstring("abc"));

        try {
          renderWithVersion(version);

          sinon.assert.calledOnceWithExactly(toString, version);
        } finally {
          toString.restore();
        }
      });
    });

    // Client-only: on the server every loaded application has an entry for its version.
    it("names an application that ERTS.appVersions doesn't have by its name alone", () => {
      ERTS.moduleMetadata = {MyModule: {app: "my_app"}};

      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(
        result,
        "    (my_app) lib/my_module.ex:11: MyModule.my_fun/1\n",
      );
    });

    it("names an Erlang module as the atom it is", () => {
      const result = render(
        frame(Type.atom("my_module"), "my_fun", Type.integer(2), [
          fileEntry("my_module.erl"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, "    my_module.erl:11: :my_module.my_fun/2\n");
    });

    it("places a frame carrying a file but no line by its file alone", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex: MyModule.my_fun/1\n");
    });

    it("places a frame by its file alone when the line it names is zero", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(0),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex: MyModule.my_fun/1\n");
    });

    it("names the column a frame reached when it carries one", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
          Type.tuple([Type.atom("column"), Type.integer(5)]),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex:11:5: MyModule.my_fun/1\n");
    });

    it("places a frame carrying no location by what was running alone", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my_fun", Type.integer(1), []),
      );

      assert.equal(result, "    MyModule.my_fun/1\n");
    });

    // The BEAM writes a frame's file as a charlist and its line as an integer,
    // but a frame an app builds can hold other terms.
    describe("location values the BEAM doesn't write", () => {
      const location = (entries) =>
        entries.map(([key, value]) => Type.tuple([Type.atom(key), value]));

      const file = Type.charlist("lib/my_module.ex");
      const line = Type.integer(11);

      for (const [name, entries, expected] of [
        [
          "binary file",
          [
            ["file", Type.bitstring("lib/my_module.ex")],
            ["line", line],
          ],
          "lib/my_module.ex:11: ",
        ],
        [
          "nil file",
          [
            ["file", Type.nil()],
            ["line", line],
          ],
          "",
        ],
        [
          "nil line",
          [
            ["file", file],
            ["line", Type.nil()],
          ],
          "lib/my_module.ex: ",
        ],
        [
          "nil column",
          [
            ["file", file],
            ["line", line],
            ["column", Type.nil()],
          ],
          "lib/my_module.ex:11: ",
        ],
        [
          "atom file and binary line",
          [
            ["file", Type.atom("abc")],
            ["line", Type.bitstring("7")],
          ],
          "abc:7: ",
        ],
        [
          "float zero line",
          [
            ["file", file],
            ["line", Type.float(0.0)],
          ],
          "lib/my_module.ex: ",
        ],
        // On the server the byte stays as it is, which a terminal shows this way.
        [
          "file with invalid UTF-8",
          [
            ["file", Bitstring.fromBytes([97, 255])],
            ["line", line],
          ],
          "a\uFFFD:11: ",
        ],
      ]) {
        it(name, () => {
          const result = render(
            frame(
              Type.alias("MyModule"),
              "my_fun",
              Type.integer(1),
              location(entries),
            ),
          );

          assert.equal(result, `    ${expected}MyModule.my_fun/1\n`);
        });
      }

      it("entry that isn't a tuple", () => {
        const result = render(
          frame(Type.alias("MyModule"), "my_fun", Type.integer(1), [
            Type.atom("abc"),
            fileEntry("lib/my_module.ex"),
          ]),
        );

        assert.equal(result, "    lib/my_module.ex: MyModule.my_fun/1\n");
      });
    });

    // The attempted function clauses come from the clause heads the runtime
    // script registers at bundle load, which unit tests don't run, so these
    // assert the messages without them.
    describe("malformed frames", () => {
      const module = Type.alias("MyModule");
      const fun = Type.atom("my_fun");
      const abc = Type.atom("abc");
      const one = Type.integer(1);
      const name = Type.bitstring("my_fun");
      const pid = Type.pid("my_node@my_host", [0, 11, 222]);

      for (const [title, term, funName, args] of [
        ["no tuple", abc, "format_stacktrace_entry/1", [abc]],
        [
          "tuple of another size",
          Type.tuple([module, fun]),
          "format_stacktrace_entry/1",
          [Type.tuple([module, fun])],
        ],
        [
          "location that's no list",
          Type.tuple([module, fun, one, abc]),
          "format_location/1",
          [abc],
        ],
        [
          "function name that's no atom",
          Type.tuple([module, name, one, Type.list()]),
          "format_mfa/3",
          [module, name, one],
        ],
        [
          "PID as the module",
          Type.tuple([pid, fun, one, Type.list()]),
          "format_mfa/3",
          [pid, fun, one],
        ],
        [
          "arity that's no integer or list",
          Type.tuple([module, fun, abc, Type.list()]),
          "format_arity/1",
          [abc],
        ],
        [
          "three elements with no function",
          Type.tuple([module, one, Type.list()]),
          "format_fa/2",
          [module, one],
        ],
      ]) {
        it(title, () => {
          assertBoxedError(
            () => render(term),
            "FunctionClauseError",
            buildFunctionClauseErrorMsg(`Exception.${funName}`, args),
          );
        });
      }

      it("improper list of args", () => {
        const args = Type.improperList([one, Type.integer(2)]);

        assertBoxedError(
          () => render(Type.tuple([module, fun, args, Type.list()])),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg('Enum."-map/2-lists^map/1-1-"/2'),
        );
      });

      it("location entry that's no pair", () => {
        const entry = Type.tuple([Type.atom("file")]);

        assertBoxedError(
          () => render(frame(module, "my_fun", one, [entry])),
          "CaseClauseError",
          "no case clause matching:\n\n    {:file}\n",
        );
      });

      // The compiled protocol raises, and is a stand-in here.
      it("surrogate in the file", () => {
        const file = Type.list([Type.integer(0xd800)]);
        const message = "invalid code point 55296";

        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .callsFake(() =>
            Interpreter.raiseError("UnicodeConversionError", message),
          );

        try {
          assertBoxedError(
            () =>
              render(
                frame(module, "my_fun", one, [
                  Type.tuple([Type.atom("file"), file]),
                ]),
              ),
            "UnicodeConversionError",
            message,
          );

          sinon.assert.calledOnceWithExactly(toString, file);
        } finally {
          toString.restore();
        }
      });

      const assertNoApplicationClause = (location) =>
        assertBoxedError(
          () => render(Type.tuple([name, fun, one, location])),
          "FunctionClauseError",
          buildFunctionClauseErrorMsg(":application.get_application/1", [name]),
        );

      it("module that's no atom", () => {
        assertNoApplicationClause(Type.list());
      });

      it("module that's no atom and location that's no list", () => {
        assertNoApplicationClause(abc);
      });

      // The protocol raises on the server, and is a stand-in here.
      it("module that's no atom and file with no text form", () => {
        const toString = sinon
          .stub(globalThis.Elixir_String_Chars, "to_string/1")
          .returns(Type.bitstring("abc"));

        try {
          assertNoApplicationClause(
            Type.keywordList([[Type.atom("file"), Type.tuple([one])]]),
          );

          sinon.assert.notCalled(toString);
        } finally {
          toString.restore();
        }
      });
    });

    it("names the arguments a frame kept in place of its arity", () => {
      const result = render(
        frame(
          Type.alias("MyModule"),
          "my_fun",
          Type.list([Type.atom("abc"), Type.integer(1)]),
          [fileEntry("lib/my_module.ex"), lineEntry(11)],
        ),
      );

      assert.equal(
        result,
        "    lib/my_module.ex:11: MyModule.my_fun(:abc, 1)\n",
      );
    });

    it("names an anonymous function after the one it was defined in", () => {
      const result = render(
        frame(Type.alias("MyModule"), "-my_fun/2-fun-0-", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(
        result,
        "    lib/my_module.ex:11: anonymous fn/1 in MyModule.my_fun/2\n",
      );
    });

    // Elixir generates names for more than anonymous functions, and only the
    // ones it generated for those name the function they came from.
    it("keeps a generated name that names no function it came from", () => {
      const result = render(
        frame(
          Type.alias("MyModule"),
          "-map/2-lists^map/1-1-",
          Type.integer(2),
          [fileEntry("lib/my_module.ex"), lineEntry(11)],
        ),
      );

      assert.equal(
        result,
        '    lib/my_module.ex:11: MyModule."-map/2-lists^map/1-1-"/2\n',
      );
    });

    it("writes a function name that could not be written as it stands quoted", () => {
      const result = render(
        frame(Type.alias("MyModule"), "my fun", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, '    lib/my_module.ex:11: MyModule."my fun"/1\n');
    });

    it("writes an operator as it stands", () => {
      const result = render(
        frame(Type.atom("my_module"), "+", Type.integer(2), [
          fileEntry("my_module.erl"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, "    my_module.erl:11: :my_module.+/2\n");
    });

    // The entries the compiler generates for a module body and a file body name
    // what they are rather than a function.
    it("names a frame generated for a module body", () => {
      const result = render(
        frame(Type.alias("MyModule"), "__MODULE__", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex:11: (module)\n");
    });

    it("names a frame generated for a file body", () => {
      const result = render(
        frame(Type.alias("MyModule"), "__FILE__", Type.integer(1), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex:11: (file)\n");
    });

    it("names the module a frame taken from a macro environment came from", () => {
      const result = render(
        frame(Type.alias("MyModule"), "__MODULE__", Type.integer(0), [
          fileEntry("lib/my_module.ex"),
          lineEntry(11),
        ]),
      );

      assert.equal(result, "    lib/my_module.ex:11: MyModule (module)\n");
    });

    // A frame can name an anonymous function rather than a module and a name.
    it("names a frame carrying a function in place of a module and a name", () => {
      const fun = clauseFunFixture(0, [], contextFixture());

      const result = render(
        Type.tuple([
          fun,
          Type.integer(0),
          Type.list([fileEntry("lib/my_module.ex"), lineEntry(11)]),
        ]),
      );

      assert.equal(
        result,
        `    lib/my_module.ex:11: ${Interpreter.inspect(fun)}/0\n`,
      );
    });
  });
});
