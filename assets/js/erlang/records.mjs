"use strict";

import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The BEAM's errors of these functions carry no error_info, so the format module is null.

const Erlang_Records = {
  // The module's own definition of the record isn't used, so the record can have other fields.
  // Start create/4
  "create/4": (module, name, fields, options) => {
    const raise = (reason) =>
      Interpreter.raiseBifError(
        reason,
        "records",
        "create",
        [module, name, fields, options],
        null,
      );

    if (!Type.isAtom(module) || !Type.isAtom(name)) raise(["badrecord", name]);

    if (!Type.isMap(options)) raise(["badmap", options]);

    const isExported = Type.mapGet(options, Type.atom("is_exported"));

    if (
      Type.mapSize(options) !== 1 ||
      isExported === undefined ||
      !Type.isBoolean(isExported) ||
      !Type.isProperList(fields)
    ) {
      raise("badarg");
    }

    const fieldNames = [];
    const values = [];

    for (const field of Type.listToArray(fields)) {
      if (!Type.isTuple(field) || Type.tupleSize(field) !== 2) raise("badarg");

      const [fieldName, value] = Type.tupleToArray(field);

      if (!Type.isAtom(fieldName)) {
        raise([
          "badfield",
          Type.tuple([Type.tuple([module, name]), fieldName]),
        ]);
      }

      fieldNames.push(fieldName);
      values.push(value);
    }

    // The BEAM looks for a field given twice only after it has checked each of them.
    if (new Set(fieldNames).size !== fieldNames.length) raise("badarg");

    const definition = Type.sharedNativeRecordDefinition(
      module,
      name,
      Type.isTrue(isExported),
      fieldNames,
    );

    return Type.nativeRecord(definition, values);
  },
  // End create/4
  // Deps: []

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

  // With _ as the name the BEAM takes a record of any type, and then doesn't look at the module.
  // Start update/4
  "update/4": (record, module, name, updates) => {
    const raise = (reason) =>
      Interpreter.raiseBifError(
        reason,
        "records",
        "update",
        [record, module, name, updates],
        null,
      );

    // Whether the BEAM sorts key1 before key2 in a map. It compares two atoms by the order they were
    // created in. The first two of every BEAM are false and true. The client can't know the order of
    // most others, so all of them go by name.
    const isKeyBefore = (key1, key2) => {
      if (Type.isAtom(key1) && Type.isAtom(key2)) {
        for (const firstAtom of [Type.boolean(false), Type.boolean(true)]) {
          if (key1 === firstAtom || key2 === firstAtom) {
            return key1 === firstAtom;
          }
        }
      }

      return Interpreter.compareTermsExactly(key1, key2) < 0;
    };

    if (!Type.isNativeRecord(record)) raise(["badrecord", record]);

    const recordModule = Type.nativeRecordModule(record);
    const recordName = Type.nativeRecordName(record);

    // Atoms are interned, so the same atom is the same object.
    if (
      name !== Type.atom("_") &&
      (module !== recordModule || name !== recordName)
    ) {
      raise(["badrecord", name]);
    }

    if (!Type.isMap(updates)) raise(["badmap", updates]);

    const definition = Type.nativeRecordDefinitionOf(record);
    const values = [...Type.nativeRecordValues(record)];

    // The smallest key the record lacks.
    let badKey;

    for (const [key, value] of Type.mapEntries(updates)) {
      const index = Type.isAtom(key)
        ? Type.nativeRecordDefinitionFieldIndex(
            definition,
            Type.atomToString(key),
          )
        : undefined;

      if (index !== undefined) {
        values[index] = value;
      } else if (badKey === undefined || isKeyBefore(key, badKey)) {
        badKey = key;
      }
    }

    if (badKey !== undefined) {
      raise([
        "badfield",
        Type.tuple([Type.tuple([recordModule, recordName]), badKey]),
      ]);
    }

    return Type.nativeRecord(definition, values);
  },
  // End update/4
  // Deps: []
};

export default Erlang_Records;
