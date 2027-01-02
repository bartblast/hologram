"use strict";

import {assert, defineRuntimeGlobals, sinon} from "../support/helpers.mjs";

import Erlang_Raw_File_Io_Delayed from "../../../assets/js/erlang/raw_file_io_delayed.mjs";
import Type from "../../../assets/js/type.mjs";
import WaitingCall from "../../../assets/js/erts/waiting_call.mjs";

defineRuntimeGlobals();

// Client-only: these tests have no Elixir consistency tests, since the BEAM opens the file with a process
// that delays the writes.
describe("Erlang_Raw_File_Io_Delayed", () => {
  describe("open_layer/3", () => {
    it("waits for the call that opens the file without the layer", () => {
      const path = Type.charlist("a.txt");
      const modes = Type.list([Type.atom("read")]);

      const result = Erlang_Raw_File_Io_Delayed["open_layer/3"](
        path,
        modes,
        Type.list([Type.atom("delayed_write")]),
      );

      assert.instanceOf(result, WaitingCall);
      assert.isNull(result.finish);

      const block = () => {};
      const scheduler = {apply: sinon.stub().returns(block)};

      assert.strictEqual(result.enter(scheduler), block);

      sinon.assert.calledOnceWithExactly(
        scheduler.apply,
        Type.atom("raw_file_io"),
        Type.atom("open"),
        Type.list([path, modes]),
      );
    });
  });
});
