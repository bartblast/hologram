"use strict";

import {assert, sinon} from "../support/helpers.mjs";

import CallStack from "../../../assets/js/erts/call_stack.mjs";
import Type from "../../../assets/js/type.mjs";

const enumFrame = {
  module: "Enum",
  function: "map",
  arityOrArgs: 2,
  file: "lib/enum.ex",
  line: 1_696,
  errorInfo: null,
};

const myModuleFrame = {
  module: "MyModule",
  function: "my_fun",
  arityOrArgs: 1,
  file: "lib/my_module.ex",
  line: 11,
  errorInfo: null,
};

function buildFrame(module, functionName, hidden = false) {
  return {
    module,
    function: functionName,
    arityOrArgs: 1,
    file: null,
    line: null,
    errorInfo: null,
    hidden,
  };
}

describe("CallStack", () => {
  beforeEach(() => {
    CallStack.reset();
  });

  describe("boxFrame()", () => {
    it("converts an Elixir module frame", () => {
      const result = CallStack.boxFrame(myModuleFrame);

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.alias("MyModule"),
          Type.atom("my_fun"),
          Type.integer(1),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("lib/my_module.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(11)]),
          ]),
        ]),
      );
    });

    it("converts a frame naming an Elixir module by its full atom text", () => {
      const frame = {
        ...myModuleFrame,
        module: "Elixir.MyModule",
        moduleIsAtom: true,
      };

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.alias("MyModule"),
          Type.atom("my_fun"),
          Type.integer(1),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("lib/my_module.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(11)]),
          ]),
        ]),
      );
    });

    it("converts a frame naming a capitalized Erlang module by its full atom text", () => {
      const frame = {...myModuleFrame, module: "MyModule", moduleIsAtom: true};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(Type.tupleGet(result, 0), Type.atom("MyModule"));
    });

    it("converts a frame naming an Elixir module named Elixir.MyModule without its prefix", () => {
      const frame = {...myModuleFrame, module: "Elixir.MyModule"};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        Type.tupleGet(result, 0),
        Type.alias("Elixir.MyModule"),
      );
    });

    it("converts an Erlang module frame", () => {
      const frame = {...enumFrame, module: "maps", function: "get"};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        result,
        Type.tuple([
          Type.atom("maps"),
          Type.atom("get"),
          Type.integer(2),
          Type.list([
            Type.tuple([Type.atom("file"), Type.charlist("lib/enum.ex")]),
            Type.tuple([Type.atom("line"), Type.integer(1_696)]),
          ]),
        ]),
      );
    });

    it("passes boxed args through in place of arity", () => {
      const args = Type.list([Type.integer(1), Type.integer(2)]);
      const frame = {...myModuleFrame, arityOrArgs: args};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(Type.tupleGet(result, 2), args);
    });

    it("appends error_info to the location", () => {
      const errorInfo = Type.map([
        [Type.atom("module"), Type.atom("my_format_module")],
      ]);

      const frame = {...myModuleFrame, errorInfo};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        Type.tupleGet(result, 3),
        Type.list([
          Type.tuple([Type.atom("file"), Type.charlist("lib/my_module.ex")]),
          Type.tuple([Type.atom("line"), Type.integer(11)]),
          Type.tuple([Type.atom("error_info"), errorInfo]),
        ]),
      );
    });

    it("omits a null file from the location", () => {
      const frame = {...myModuleFrame, file: null};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        Type.tupleGet(result, 3),
        Type.list([Type.tuple([Type.atom("line"), Type.integer(11)])]),
      );
    });

    it("omits a null line from the location", () => {
      const frame = {...myModuleFrame, line: null};

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        Type.tupleGet(result, 3),
        Type.list([
          Type.tuple([Type.atom("file"), Type.charlist("lib/my_module.ex")]),
        ]),
      );
    });

    it("converts a fun's frame to a 3-element tuple", () => {
      const fun = Type.compiledFunction(
        Type.atom("my_module"),
        "-my_fun/0-fun-0-",
        1,
        0,
        12345,
        [],
        (x) => x,
      );

      const frame = {
        fun,
        module: null,
        function: null,
        arityOrArgs: Type.list([Type.integer(1)]),
        file: null,
        line: null,
        errorInfo: null,
      };

      assert.deepStrictEqual(
        CallStack.boxFrame(frame),
        Type.tuple([fun, Type.list([Type.integer(1)]), Type.list()]),
      );
    });

    it("converts an all-null frame", () => {
      const frame = {
        module: null,
        function: null,
        arityOrArgs: null,
        file: null,
        line: null,
        errorInfo: null,
      };

      const result = CallStack.boxFrame(frame);

      assert.deepStrictEqual(
        result,
        Type.tuple([Type.nil(), Type.nil(), Type.nil(), Type.list()]),
      );
    });
  });

  describe("dropNamelessEntries()", () => {
    const entry = (...elems) => Type.tuple([...elems, Type.list()]);
    const nameless = entry(Type.nil(), Type.nil(), Type.integer(0));

    it("drops the entries with no module and function", () => {
      const first = entry(Type.nil(), Type.atom("my_fun"), Type.integer(0));
      const second = entry(Type.atom("lists"), Type.nil(), Type.integer(0));

      assert.deepStrictEqual(
        CallStack.dropNamelessEntries(
          Type.list([nameless, first, nameless, second]),
        ),
        Type.list([first, second]),
      );
    });

    it("keeps the entry of a fun and terms that aren't entries", () => {
      const stacktrace = Type.list([
        entry(Type.nil(), Type.nil()),
        Type.integer(1),
      ]);

      assert.deepStrictEqual(
        CallStack.dropNamelessEntries(stacktrace),
        stacktrace,
      );
    });

    it("gives an empty list when nothing is left", () => {
      assert.deepStrictEqual(
        CallStack.dropNamelessEntries(Type.list([nameless])),
        Type.list(),
      );
    });
  });

  describe("boxFrames()", () => {
    const functionNames = (stacktrace) =>
      Type.listToArray(stacktrace).map((entry) =>
        Type.atomToString(Type.tupleGet(entry, 1)),
      );

    const numberedFrames = (count) =>
      Array.from({length: count}, (_elem, index) =>
        buildFrame("MyModule", `fun_${index + 1}`),
      );

    afterEach(() => {
      sinon.restore();
    });

    it("converts the frames, keeping their order", () => {
      assert.deepStrictEqual(
        CallStack.boxFrames([myModuleFrame, enumFrame]),
        Type.list([
          CallStack.boxFrame(myModuleFrame),
          CallStack.boxFrame(enumFrame),
        ]),
      );
    });

    it("gives an empty list for no frames", () => {
      assert.deepStrictEqual(CallStack.boxFrames([]), Type.list());
    });

    it("gives all of 8 frames", () => {
      const result = CallStack.boxFrames(numberedFrames(8));

      assert.equal(Type.listLength(result), 8);
    });

    it("gives the first 8 of more frames and boxes only those", () => {
      const boxFrame = sinon.spy(CallStack, "boxFrame");
      const result = CallStack.boxFrames(numberedFrames(10));

      assert.deepStrictEqual(
        functionNames(result),
        [1, 2, 3, 4, 5, 6, 7, 8].map((i) => `fun_${i}`),
      );

      sinon.assert.callCount(boxFrame, 8);
    });

    it("gives as many entries as the backtrace depth", () => {
      CallStack.backtraceDepth = 3;

      const result = CallStack.boxFrames(numberedFrames(10));

      assert.deepStrictEqual(functionNames(result), [
        "fun_1",
        "fun_2",
        "fun_3",
      ]);
    });

    it("gives no entries when the backtrace depth is 0", () => {
      CallStack.backtraceDepth = 0;

      const result = CallStack.boxFrames(numberedFrames(10));

      assert.deepStrictEqual(result, Type.list());
    });

    it("gives as many entries as the given depth, whatever the backtrace depth is", () => {
      CallStack.backtraceDepth = 3;

      const result = CallStack.boxFrames(numberedFrames(10), 2);

      assert.deepStrictEqual(functionNames(result), ["fun_1", "fun_2"]);
    });

    it("gives one entry for equal frames in a row, before it counts the entries", () => {
      const recursive = Array.from({length: 20}, () => ({...myModuleFrame}));

      const result = CallStack.boxFrames([
        enumFrame,
        ...recursive,
        ...numberedFrames(10),
      ]);

      assert.deepStrictEqual(functionNames(result), [
        "map",
        "my_fun",
        ...[1, 2, 3, 4, 5, 6].map((i) => `fun_${i}`),
      ]);
    });

    it("keeps equal frames that aren't in a row", () => {
      const result = CallStack.boxFrames([
        myModuleFrame,
        enumFrame,
        myModuleFrame,
      ]);

      assert.deepStrictEqual(functionNames(result), [
        "my_fun",
        "map",
        "my_fun",
      ]);
    });

    const differences = {
      arityOrArgs: 2,
      errorInfo: Type.map(),
      file: "lib/other.ex",
      fun: Type.atom("my_fun"),
      function: "other_fun",
      line: 12,
      module: "OtherModule",
      moduleIsAtom: true,
    };

    for (const [field, value] of Object.entries(differences)) {
      it(`keeps frames in a row that differ in ${field}`, () => {
        const other = {...myModuleFrame, [field]: value};

        assert.deepStrictEqual(
          CallStack.boxFrames([other, myModuleFrame]),
          Type.list([
            CallStack.boxFrame(other),
            CallStack.boxFrame(myModuleFrame),
          ]),
        );
      });
    }

    it("keeps frames in a row that differ only in their site", () => {
      const entry = CallStack.boxFrame(myModuleFrame);

      const result = CallStack.boxFrames([
        {...myModuleFrame, site: 1},
        {...myModuleFrame, site: 2},
        {...myModuleFrame, site: 2},
      ]);

      assert.deepStrictEqual(result, Type.list([entry, entry]));
    });

    it("takes a frame without a site as one whose site is 0", () => {
      const result = CallStack.boxFrames([
        myModuleFrame,
        {...myModuleFrame, site: 0},
      ]);

      assert.deepStrictEqual(
        result,
        Type.list([CallStack.boxFrame(myModuleFrame)]),
      );
    });
  });

  describe("frames()", () => {
    it("returns the array of the current frames itself, innermost last", () => {
      const installed = [myModuleFrame];
      CallStack.swap(installed);
      CallStack.push(enumFrame);

      assert.strictEqual(CallStack.frames(), installed);
      assert.deepStrictEqual(installed, [myModuleFrame, enumFrame]);
    });
  });

  describe("hideErlangFrame()", () => {
    it("hides the innermost frame when it is the named erlang function's", () => {
      const applyFrame = buildFrame("erlang", "apply");

      CallStack.push(myModuleFrame);
      CallStack.push(applyFrame);
      CallStack.hideErlangFrame("apply");

      assert.isTrue(applyFrame.hidden);
      assert.deepStrictEqual(CallStack.snapshot(), [myModuleFrame]);
    });

    it("leaves the innermost frame of another function visible", () => {
      const frame = buildFrame("erlang", "exit");

      CallStack.push(frame);
      CallStack.hideErlangFrame("apply");

      assert.isFalse(frame.hidden);
    });

    it("leaves a frame of another module visible", () => {
      const frame = buildFrame("my_module", "apply");

      CallStack.push(frame);
      CallStack.hideErlangFrame("apply");

      assert.isFalse(frame.hidden);
    });

    it("does nothing when the stack is empty", () => {
      CallStack.hideErlangFrame("apply");

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("hintOf()", () => {
    it("gives the hint of the frame an entry was made from, which the entry doesn't show", () => {
      const entry = CallStack.boxFrame({...myModuleFrame, hint: "my hint"});

      assert.equal(CallStack.hintOf(entry), "my hint");
      assert.deepStrictEqual(entry, CallStack.boxFrame(myModuleFrame));
    });

    it("gives null for an entry whose frame has no hint", () => {
      assert.isNull(CallStack.hintOf(CallStack.boxFrame(myModuleFrame)));
    });
  });

  describe("newFrame()", () => {
    it("returns a frame of the function with no location", () => {
      const frame = CallStack.newFrame("my_module", "my_fun", 2);

      assert.deepStrictEqual(frame, {
        module: "my_module",
        moduleIsAtom: true,
        function: "my_fun",
        arityOrArgs: 2,
        file: null,
        line: null,
        errorInfo: null,
        hidden: false,
        site: 0,
      });

      assert.deepStrictEqual(
        CallStack.boxFrame(frame),
        Type.tuple([
          Type.atom("my_module"),
          Type.atom("my_fun"),
          Type.integer(2),
          Type.list(),
        ]),
      );
    });
  });

  describe("peek()", () => {
    it("returns the innermost frame", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);

      assert.equal(CallStack.peek(), enumFrame);
    });

    it("doesn't remove the returned frame", () => {
      CallStack.push(myModuleFrame);
      CallStack.peek();

      assert.deepStrictEqual(CallStack.snapshot(), [myModuleFrame]);
    });

    it("returns undefined when the stack is empty", () => {
      assert.isUndefined(CallStack.peek());
    });
  });

  describe("pop()", () => {
    it("removes the innermost frame", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);
      CallStack.pop();

      assert.deepStrictEqual(CallStack.snapshot(), [myModuleFrame]);
    });

    it("returns the removed frame", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);

      assert.equal(CallStack.pop(), enumFrame);
    });

    it("returns undefined when the stack is empty", () => {
      assert.isUndefined(CallStack.pop());
    });
  });

  describe("push()", () => {
    it("adds the frame to an empty stack", () => {
      CallStack.push(myModuleFrame);

      assert.deepStrictEqual(CallStack.snapshot(), [myModuleFrame]);
    });

    it("adds the frame as the new innermost one", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);

      assert.deepStrictEqual(CallStack.snapshot(), [enumFrame, myModuleFrame]);
    });
  });

  describe("revealApplyCaller()", () => {
    it("unhides the hidden frame below the erlang:apply frames", () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);

      CallStack.push(callerFrame);
      CallStack.push(buildFrame("erlang", "apply", true));
      CallStack.push(buildFrame("erlang", "apply"));
      CallStack.revealApplyCaller();

      assert.isFalse(callerFrame.hidden);
    });

    it("unhides the hidden frame on top when apply has no frame of its own", () => {
      const callerFrame = buildFrame("my_module", "my_fun", true);

      CallStack.push(callerFrame);
      CallStack.revealApplyCaller();

      assert.isFalse(callerFrame.hidden);
    });

    it("leaves the caller's site alone when apply calls a function that raises", () => {
      const callerFrame = {...buildFrame("my_module", "my_fun"), site: 3};

      CallStack.push(callerFrame);
      CallStack.push(buildFrame("erlang", "apply"));
      CallStack.revealApplyCaller();

      assert.equal(callerFrame.site, 3);
    });

    it("gives the caller a site no waiting frame has when apply itself fails", () => {
      const callerFrame = {...buildFrame("my_module", "my_fun"), site: 3};

      CallStack.push(callerFrame);
      CallStack.push(buildFrame("erlang", "apply"));
      CallStack.revealApplyCaller(true);

      assert.equal(callerFrame.site, -1);
    });

    it("leaves the frames below the caller alone", () => {
      const outerFrame = buildFrame("my_module", "my_outer_fun", true);

      CallStack.push(outerFrame);
      CallStack.push(buildFrame("my_module", "my_fun"));
      CallStack.push(buildFrame("erlang", "apply"));
      CallStack.revealApplyCaller();

      assert.isTrue(outerFrame.hidden);
    });

    it("does nothing when the stack holds only erlang:apply frames", () => {
      const frame = buildFrame("erlang", "apply");

      CallStack.push(frame);
      CallStack.revealApplyCaller();

      assert.deepStrictEqual(CallStack.snapshot(), [frame]);
    });

    it("does nothing when the stack is empty", () => {
      CallStack.revealApplyCaller();

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("reset()", () => {
    it("clears the stack", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);
      CallStack.reset();

      assert.deepStrictEqual(CallStack.snapshot(), []);
    });
  });

  describe("snapshot()", () => {
    it("returns an empty array when the stack is empty", () => {
      assert.deepStrictEqual(CallStack.snapshot(), []);
    });

    it("returns the frames innermost first", () => {
      CallStack.push(myModuleFrame);
      CallStack.push(enumFrame);

      assert.deepStrictEqual(CallStack.snapshot(), [enumFrame, myModuleFrame]);
    });

    it("returns frames by reference", () => {
      CallStack.push(myModuleFrame);

      assert.equal(CallStack.snapshot()[0], myModuleFrame);
    });

    it("returns a copy that a later push doesn't affect", () => {
      CallStack.push(myModuleFrame);

      const snapshot = CallStack.snapshot();
      CallStack.push(enumFrame);

      assert.deepStrictEqual(snapshot, [myModuleFrame]);
    });

    it("leaves out hidden frames", () => {
      const hiddenFrame = buildFrame("my_module", "my_fun", true);

      CallStack.push(myModuleFrame);
      CallStack.push(hiddenFrame);
      CallStack.push(enumFrame);

      assert.deepStrictEqual(CallStack.snapshot(), [enumFrame, myModuleFrame]);
    });

    it("returns the frames of the given stack", () => {
      const hiddenFrame = buildFrame("my_module", "my_fun", true);
      const frames = [myModuleFrame, hiddenFrame, enumFrame];

      CallStack.push(hiddenFrame);

      assert.deepStrictEqual(CallStack.snapshot(frames), [
        enumFrame,
        myModuleFrame,
      ]);

      assert.deepStrictEqual(frames, [myModuleFrame, hiddenFrame, enumFrame]);
    });

    it("returns a copy that a later pop doesn't affect", () => {
      CallStack.push(myModuleFrame);

      const snapshot = CallStack.snapshot();
      CallStack.pop();

      assert.deepStrictEqual(snapshot, [myModuleFrame]);
    });
  });

  describe("swap()", () => {
    it("installs the given frames and returns the previous ones", () => {
      CallStack.push(enumFrame);

      const installed = [myModuleFrame];
      const previous = CallStack.swap(installed);

      assert.deepStrictEqual(previous, [enumFrame]);
      assert.deepStrictEqual(CallStack.snapshot(), [myModuleFrame]);

      CallStack.push(enumFrame);

      assert.deepStrictEqual(installed, [myModuleFrame, enumFrame]);

      CallStack.swap(previous);

      assert.deepStrictEqual(CallStack.snapshot(), [enumFrame]);
    });
  });

  describe("unboxTopFrame()", () => {
    const errorInfo = Type.map([
      [Type.atom("cause"), Type.atom("badopt")],
      [Type.atom("module"), Type.atom("erl_stdlib_errors")],
    ]);

    const boxedFrame = (location) =>
      Type.tuple([
        Type.atom("maps"),
        Type.atom("get"),
        Type.list([Type.atom("abc"), Type.integer(123)]),
        location,
      ]);

    it("reads the identity and the args of the innermost entry", () => {
      const stacktrace = Type.list([
        boxedFrame(Type.list()),
        boxedFrame(Type.list()),
      ]);

      assert.deepStrictEqual(CallStack.unboxTopFrame(stacktrace), {
        arityOrArgs: Type.list([Type.atom("abc"), Type.integer(123)]),
        errorInfo: null,
        function: Type.atom("get"),
        module: Type.atom("maps"),
      });
    });

    it("reads a bare arity", () => {
      const frame = Type.tuple([
        Type.atom("maps"),
        Type.atom("get"),
        Type.integer(2),
        Type.list(),
      ]);

      const result = CallStack.unboxTopFrame(Type.list([frame]));

      assert.deepStrictEqual(result.arityOrArgs, Type.integer(2));
    });

    it("reads the error_info map the location names", () => {
      const location = Type.list([
        Type.tuple([Type.atom("file"), Type.charlist("lib/maps.ex")]),
        Type.tuple([Type.atom("error_info"), errorInfo]),
      ]);

      const result = CallStack.unboxTopFrame(Type.list([boxedFrame(location)]));

      assert.deepStrictEqual(result.errorInfo, errorInfo);
    });

    it("resolves a location naming error_info more than once to the first", () => {
      const otherErrorInfo = Type.map([
        [Type.atom("module"), Type.atom("erl_erts_errors")],
      ]);

      const location = Type.list([
        Type.tuple([Type.atom("error_info"), errorInfo]),
        Type.tuple([Type.atom("error_info"), otherErrorInfo]),
      ]);

      const result = CallStack.unboxTopFrame(Type.list([boxedFrame(location)]));

      assert.deepStrictEqual(result.errorInfo, errorInfo);
    });

    it("names no error_info when the location has none", () => {
      const location = Type.list([
        Type.tuple([Type.atom("line"), Type.integer(11)]),
      ]);

      const result = CallStack.unboxTopFrame(Type.list([boxedFrame(location)]));

      assert.isNull(result.errorInfo);
    });

    it("names no error_info when the location isn't a list", () => {
      const result = CallStack.unboxTopFrame(
        Type.list([boxedFrame(Type.atom("abc"))]),
      );

      assert.isNull(result.errorInfo);
    });

    it("returns null when the stacktrace isn't a list", () => {
      assert.isNull(CallStack.unboxTopFrame(Type.atom("abc")));
    });

    it("returns null when the stacktrace is empty", () => {
      assert.isNull(CallStack.unboxTopFrame(Type.list()));
    });

    it("returns null when the innermost entry isn't a tuple", () => {
      assert.isNull(CallStack.unboxTopFrame(Type.list([Type.atom("abc")])));
    });

    it("returns null when the innermost entry isn't a 4-element tuple", () => {
      const frame = Type.tuple([
        Type.atom("maps"),
        Type.atom("get"),
        Type.integer(2),
      ]);

      assert.isNull(CallStack.unboxTopFrame(Type.list([frame])));
    });
  });
});
