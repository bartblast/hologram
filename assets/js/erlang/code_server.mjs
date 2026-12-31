"use strict";

import Erlang from "./erlang.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// The client doesn't run the code_server process, which would add about 120 KB gzipped to a page, and
// keeps what the process knows in the code table (see erts/code_table.mjs). So these functions are
// hand-ported, not compiled: OTP's versions send the process a request or read its ETS table. The
// functions of code that call them are compiled, except code:which/1.
const Erlang_Code_Server = {
  // Mirrors OTP's private get_name/1, the application a code path folder is named after, for a folder
  // given as an array of characters. Returns an array of characters too.
  // Start _folder_name/1
  "_folder_name/1": (chars) => {
    const EBIN = "101,98,105,110";
    const HYPHEN = 45;
    const SLASH = 47;

    const parts = [[]];

    for (const char of chars) {
      if (char === SLASH) {
        parts.push([]);
      } else {
        parts.at(-1).push(char);
      }
    }

    const folders = parts.filter((part) => part.length > 0);

    if (chars[0] === SLASH) {
      folders.unshift([SLASH]);
    }

    const folder = folders.pop() ?? [];
    const name = (folder.join() === EBIN && folders.pop()) || folder;

    return name.slice(0, [...name, HYPHEN].indexOf(HYPHEN));
  },
  // End _folder_name/1
  // Deps: []

  // Returns the characters of a file name as filename:join/1 takes it, a list of characters, atoms and
  // such lists, or an atom. Returns null for a term that isn't one.
  // Start _path_chars/1
  "_path_chars/1": (term) => {
    const chars = [];

    // The terms left to read, the next one last. The lists can nest deeper than JavaScript's call stack.
    const pending = [term];

    while (pending.length > 0) {
      const item = pending.pop();

      if (Type.isAtom(item)) {
        for (const char of Type.atomToString(item)) {
          chars.push(char.codePointAt(0));
        }
      } else if (Type.isProperList(item)) {
        for (const nested of Type.listToArray(item).toReversed()) {
          pending.push(nested);
        }
      } else if (Type.isInteger(item) && item !== term) {
        chars.push(item);
      } else {
        return null;
      }
    }

    return chars;
  },
  // End _path_chars/1
  // Deps: []

  // Answers the requests of code's functions in the caller. The client has no file system, so a request
  // about a folder or a file gets what the server answers for one that isn't there. The requests that are
  // about loading a module are answered in erts/code_loader.mjs.
  // Start call/1
  "call/1": (request) => {
    const table = ERTS.codeTable;

    const nameOf = (term) =>
      term && Type.isAtom(term) ? Type.atomToString(term) : null;

    // Returns the tag of a request with the number of its params, like "purge/1", and the params. The
    // requests without params are atoms, so a tuple with a tag alone isn't a request.
    const parse = (term) => {
      const [tag, ...params] = !Type.isTuple(term)
        ? [term]
        : Type.tupleSize(term) > 1
          ? Type.tupleToArray(term)
          : [];

      return [`${nameOf(tag)}/${params.length}`, params];
    };

    const [kind, params] = parse(request);
    const [param] = params;

    const buildError = (reason) => Type.tuple([Type.atom("error"), reason]);
    const badName = () => buildError(Type.atom("bad_name"));
    const badDirectory = () => buildError(Type.atom("bad_directory"));

    // Only pages whose code can load a module have the loader.
    const answer = ERTS.codeLoader?.answer(kind, params);

    if (answer) {
      return answer;
    }

    // Null when the first param isn't an atom, which the server checks for the requests about a module's
    // code.
    const moduleName = nameOf(param);

    if (moduleName !== null) {
      switch (kind) {
        case "delete/1": {
          const isDeleted =
            !table.hasOldCode(moduleName) && table.deleteModule(moduleName);

          if (isDeleted) {
            table.files.delete(moduleName);
          }

          return Type.boolean(isDeleted);
        }

        case "get_object_code/1":
          return Type.atom("error");

        case "get_object_code_for_loading/1":
          if (table.isLoaded(moduleName)) {
            return Type.tuple([Type.atom("module"), param]);
          }

          return buildError(Type.atom("nofile"));

        case "purge/1":
          return Type.boolean(table.purge(moduleName));

        case "soft_purge/1":
          return Type.boolean(table.softPurge(moduleName));
      }
    }

    switch (kind) {
      case "add_path/3":
        return badDirectory();

      case "add_paths/3":
      case "clear_cache/0":
      case "del_paths/1":
        return Type.atom("ok");

      case "all_loaded/0":
        return Type.list(
          table
            .serverFiles()
            .map(([name, file]) => Type.tuple([Type.atom(name), file])),
        );

      // OTP's server means to give this error for a bad name, but crashes, which stops the node.
      case "del_path/1":
        return Erlang_Code_Server["_path_chars/1"](param) === null
          ? badName()
          : Type.boolean(false);

      case "dir/1":
        switch (parse(param)[0]) {
          case "compiler_dir/0":
          case "root_dir/0":
            return Type.charlist("");

          case "lib_dir/0":
            return Type.charlist("/lib");

          case "lib_dir/1":
          case "lib_dir/2":
          case "priv_dir/1":
            return badName();
        }

        return Type.atom("bad request to code");

      case "get_path/0":
        return Type.list();

      // OTP checks the name, and then whether the folder is there.
      case "replace_path/3": {
        const [name, folder] = params;
        const chars = Erlang_Code_Server["_path_chars/1"](folder);

        if (chars === null || !(Type.isAtom(name) || Type.isList(name))) {
          return buildError(
            Type.tuple([Type.atom("badarg"), Type.list([name, folder])]),
          );
        }

        const nameChars = Type.isAtom(name)
          ? Type.list(Erlang_Code_Server["_path_chars/1"](name))
          : name;

        const folderName = Type.list(
          Erlang_Code_Server["_folder_name/1"](chars),
        );

        return Interpreter.isStrictlyEqual(nameChars, folderName)
          ? badDirectory()
          : badName();
      }

      case "set_path/2":
        return Type.isEmptyList(param) ? Type.boolean(true) : badDirectory();

      case "stick_dir/1":
      case "unstick_dir/1":
        return Type.atom("error");

      case "stick_mod/1":
      case "unstick_mod/1":
        if (moduleName !== null) {
          table.stick(moduleName, kind === "stick_mod/1");
        }

        return Type.boolean(true);

      case "where_is_file/1":
        return Type.atom("non_existing");
    }

    // The server would ignore the request, and the caller would wait forever. This is what OTP's version
    // raises when no process has the server's name.
    Interpreter.raiseBifError("badarg", "erlang", "send", [
      Type.atom("code_server"),
      Type.tuple([Type.atom("code_call"), Erlang["self/0"](), request]),
    ]);
  },
  // End call/1
  // Deps: [:code_server._folder_name/1, :code_server._path_chars/1, :erlang.self/0]

  // The server looks for a module's file when the module is used, which embedded mode doesn't do. The
  // client answers that there's no file.
  // Start get_mode/0
  "get_mode/0": () => Type.atom("interactive"),
  // End get_mode/0
  // Deps: []

  // A page with a GenServer has this function for its crash reports, which only check for false, and
  // so has a page with code:which/1. When nothing else on the page needs the code table, it isn't there,
  // and no module is loaded at run time.
  // Start is_loaded/1
  "is_loaded/1": (module) => {
    let file = null;

    if (Type.isAtom(module)) {
      if (ERTS.codeTable) {
        file = ERTS.codeTable.serverFile(Type.atomToString(module));
      } else if (Interpreter.moduleProxy(module)) {
        file = Type.list();
      }
    }

    return file === null
      ? Type.boolean(false)
      : Type.tuple([Type.atom("file"), file]);
  },
  // End is_loaded/1
  // Deps: []

  // Start is_sticky/1
  "is_sticky/1": (module) =>
    Type.boolean(
      Type.isTrue(Erlang["module_loaded/1"](module)) &&
        ERTS.codeTable.isSticky(Type.atomToString(module)),
    ),
  // End is_sticky/1
  // Deps: [:erlang.module_loaded/1]
};

export default Erlang_Code_Server;
