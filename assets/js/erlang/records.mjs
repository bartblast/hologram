"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The BEAM's errors of these functions carry no error_info, so the format module is null.

const Erlang_Records = {
  // Start get/2
  "get/2": (key, record) => {
    const value =
      Type.isAtom(key) && Type.isNativeRecord(record)
        ? Type.nativeRecordGet(record, Type.atomToString(key))
        : undefined;

    if (value === undefined) {
      Interpreter.raiseBifError(
        "badarg",
        "records",
        "get",
        [key, record],
        null,
      );
    }

    return value;
  },
  // End get/2
  // Deps: []

  // The BEAM knows only the definitions of loaded modules and gives badarg for the others. The client
  // likewise knows only the definitions the page has, so a module whose records it doesn't have gives
  // badarg too.
  // Start get_definition/2
  "get_definition/2": (module, name) => {
    const entry =
      Type.isAtom(module) && Type.isAtom(name)
        ? Interpreter.nativeRecordEntry(
            Type.atomToString(module),
            Type.atomToString(name),
          )
        : undefined;

    if (entry === undefined) {
      Interpreter.raiseBifError(
        "badarg",
        "records",
        "get_definition",
        [module, name],
        null,
      );
    }

    const {definition, defaults} = entry;

    const options = Type.map([
      [
        Type.atom("is_exported"),
        Type.boolean(Type.nativeRecordDefinitionIsExported(definition)),
      ],
    ]);

    const fields = Type.nativeRecordDefinitionFieldNames(definition).map(
      (fieldName, index) =>
        defaults[index] === undefined
          ? fieldName
          : Type.tuple([fieldName, defaults[index]]),
    );

    return Type.tuple([options, Type.list(fields)]);
  },
  // End get_definition/2
  // Deps: []

  // Start get_field_names/1
  "get_field_names/1": (record) => {
    if (!Type.isNativeRecord(record)) {
      Interpreter.raiseBifError(
        ["badrecord", record],
        "records",
        "get_field_names",
        [record],
        null,
      );
    }

    return Type.list(Type.nativeRecordFieldNames(record));
  },
  // End get_field_names/1
  // Deps: []

  // Start get_module/1
  "get_module/1": (record) => {
    if (!Type.isNativeRecord(record)) {
      Interpreter.raiseBifError(
        "badarg",
        "records",
        "get_module",
        [record],
        null,
      );
    }

    return Type.nativeRecordModule(record);
  },
  // End get_module/1
  // Deps: []

  // Start get_name/1
  "get_name/1": (record) => {
    if (!Type.isNativeRecord(record)) {
      Interpreter.raiseBifError(
        "badarg",
        "records",
        "get_name",
        [record],
        null,
      );
    }

    return Type.nativeRecordName(record);
  },
  // End get_name/1
  // Deps: []

  // Start is_exported/1
  "is_exported/1": (record) => {
    if (!Type.isNativeRecord(record)) {
      Interpreter.raiseBifError(
        ["badrecord", record],
        "records",
        "is_exported",
        [record],
        null,
      );
    }

    return Type.boolean(Type.nativeRecordIsExported(record));
  },
  // End is_exported/1
  // Deps: []
};

export default Erlang_Records;
