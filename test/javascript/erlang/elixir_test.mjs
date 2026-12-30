"use strict";

import {
  assertBoxedStrictEqual,
  defineRuntimeGlobals,
} from "../support/helpers.mjs";

import Erlang_Elixir from "../../../assets/js/erlang/elixir.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

describe("Erlang_Elixir", () => {
  // A local function of :elixir, so it has no Elixir consistency test.
  describe("drop_common/3", () => {
    const drop_common = Erlang_Elixir["drop_common/3"];

    const frame = (module, fun = "my_fun") =>
      Type.tuple([
        Type.atom(module),
        Type.atom(fun),
        Type.integer(1),
        Type.list(),
      ]);

    const a = frame("a");
    const b = frame("b");
    const c = frame("c");
    const d = frame("d");
    const elixir = frame("elixir");

    function assertDropped(current, pruned, toDrop, expected) {
      assertBoxedStrictEqual(
        drop_common(
          Type.list(current),
          Type.list(pruned),
          Type.boolean(toDrop),
        ),
        Type.list(expected),
      );
    }

    it("drops the frames both lists start with", () => {
      assertDropped([a, b], [a, b, c, d], false, [c, d]);
    });

    it("skips the current frames that the other list doesn't have", () => {
      assertDropped([a, c, b], [a, b, d], false, [d]);
    });

    it("compares whole frames", () => {
      assertDropped([frame("a", "other_fun")], [a, b], false, [a, b]);
    });

    it("drops a frame of :elixir after the common ones", () => {
      assertDropped([a], [a, elixir, b], false, [b]);
    });

    it("drops a frame of :elixir when no frame is common", () => {
      assertDropped([a], [elixir, b], false, [b]);
      assertDropped([a], [elixir, b], true, [b]);
    });

    it("drops one more frame when no frame is common and it's told to", () => {
      assertDropped([a], [b, c], true, [c]);
    });

    it("drops no more frames when no frame is common and it's not told to", () => {
      assertDropped([a], [b, c], false, [b, c]);
    });

    it("drops no more frames after a common one, even when it's told to", () => {
      assertDropped([a], [a, b, c], true, [b, c]);
    });

    it("gives an empty list when all the frames are common", () => {
      assertDropped([a, b], [a], true, []);
    });

    it("gives an empty list when there are no frames to drop", () => {
      assertDropped([a], [], true, []);
    });

    // On the BEAM the current stacktrace is never empty.
    it("keeps all the frames when the current stacktrace is empty", () => {
      assertDropped([], [a, b], true, [a, b]);
      assertDropped([], [elixir, b], false, [elixir, b]);
      assertDropped([], [], true, []);
    });
  });
});
