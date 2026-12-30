"use strict";

import HologramBoxedError from "../errors/boxed_error.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Elixir_Errors = {
  // Ported because the compiled version opens the file, which the client can't do, so it would raise
  // an error in place of printing the one in the evaluated code. nil is what the compiled version
  // returns for a file it can't open. The server also prints the source line when it can read the file.
  // Start get_file_line/2
  "get_file_line/2": (_file, _lineNumber) => Type.nil(),
  // End get_file_line/2
  // Deps: []

  // Ported because the compiled version takes the tail of a stacktrace, which is empty with client
  // stacktraces off, so it would raise badarg in place of every compile and syntax error.
  // Start raise/3
  "raise/3": (kind, message, opts) => {
    const fields = Type.list([
      Type.tuple([Type.atom("description"), message]),
      ...Type.listToArray(opts),
    ]);

    const exception = Interpreter.applySync(
      kind,
      Type.atom("exception"),
      Type.list([fields]),
    );

    const error = HologramBoxedError.underived(exception);
    const topFrame = error.stacktrace[0];

    // The trace starts at the caller.
    if (
      topFrame?.module === "elixir_errors" &&
      topFrame.function === "raise" &&
      topFrame.arityOrArgs === 3
    ) {
      error.stacktrace = error.stacktrace.slice(1);
    }

    error.rederive();

    throw error;
  },
  // End raise/3
  // Deps: []
};

export default Erlang_Elixir_Errors;
