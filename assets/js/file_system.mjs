"use strict";

// Given by the runtime (see provideDeps()). This class is in a script of its own, and imports of
// them would put a second copy of the runtime's state in it.
let Bitstring = null;
let ERTS = null;
let Type = null;

// The client's files, behind the ports of Erlang's file module. They are in the browser's private file
// system (OPFS), so all the tabs of the origin share them. There are no links in it.
//
// A path is given as a JS string, not empty, without null characters. A byte of a binary path that
// isn't valid UTF-8 is a lone surrogate in it (see Bitstring.toJoinableText()). A path that isn't
// absolute starts at the working directory (see ERTS.workingDirectory). The functions that read
// take the one from the time of the call, as they get it before the first await.
//
// The functions that read give a promise of {ok, Value} or {error, Reason} terms, like the file module.
export default class FileSystem {
  // The directory in the root of OPFS that is "/" for the app. The page snapshots are beside it, so
  // the app can't reach them. The first write makes it, and until then "/" is empty.
  static #ROOT_NAME = "hologram_files";

  // By the name of the DOMException a browser gives.
  static #REASONS = {
    InvalidModificationError: "eexist",
    NoModificationAllowedError: "ebusy",
    NotAllowedError: "eacces",
    NotFoundError: "enoent",
    QuotaExceededError: "enospc",
    SecurityError: "eacces",
    TypeMismatchError: "enotdir",
  };

  // Settles after the last change of the working directory.
  static #workingDirectoryChange = Promise.resolve();

  // Gives the file_info record of a file or a directory, with the times in seconds since the epoch.
  // OPFS keeps only the time a file was last modified, and no time for a directory, which gets the
  // epoch.
  static info(path) {
    return $.#attempt(async () => {
      const {file, handle} = await $.#locate(path);
      const {lastModified, size} = file
        ? await handle.getFile()
        : {lastModified: 0, size: 0};

      const time = Type.integer(Math.floor(lastModified / 1000));

      return Type.tuple([
        Type.atom("file_info"),
        Type.integer(size),
        Type.atom(file ? "regular" : "directory"),
        Type.atom("read_write"),
        // The times of the last access, modification and change.
        time,
        time,
        time,
        // The mode.
        Type.integer(file ? 0o100644 : 0o40755),
        // The number of links.
        Type.integer(1),
        // The two device numbers, the inode, the user id and the group id.
        ...Array(5).fill(Type.integer(0)),
      ]);
    });
  }

  // Gives the names of the entries of a directory, as charlists, in no particular order.
  static listDirectory(path) {
    return $.#attempt(async () => {
      const {file, handle} = await $.#locate(path);

      if (file) {
        throw $.#error("enotdir");
      }

      const names = [];

      if (handle !== null) {
        for await (const name of handle.keys()) {
          names.push(Type.charlist(name));
        }
      }

      return Type.list(names);
    });
  }

  // Gives the class the runtime's classes it uses, before its first use.
  static provideDeps(deps) {
    ({Bitstring, ERTS, Type} = deps);
  }

  static readFile(path) {
    return $.#attempt(async () => {
      const {file, handle} = await $.#locate(path);

      if (!file) {
        throw $.#error("eisdir");
      }

      const content = await handle.getFile();

      return Bitstring.fromBytes(new Uint8Array(await content.arrayBuffer()));
    });
  }

  // Gives a promise of {ok, Path} with the new working directory. The changes are made one after
  // another, as on the BEAM, so the last call counts, and a relative path starts at the directory that
  // the call before it set.
  static setWorkingDirectory(path) {
    const change = $.#workingDirectoryChange.then(() =>
      $.#changeWorkingDirectory(path),
    );

    $.#workingDirectoryChange = change.catch(() => {});

    return change;
  }

  static #changeWorkingDirectory(path) {
    return $.#attempt(async () => {
      const {file, names} = await $.#locate(path);

      if (file) {
        throw $.#error("enotdir");
      }

      ERTS.workingDirectory = `/${names.join("/")}`;

      return Type.charlist(ERTS.workingDirectory);
    });
  }

  static async #attempt(operation) {
    try {
      return Type.tuple([Type.atom("ok"), await operation()]);
    } catch (error) {
      // An error of our own code isn't one of the file system.
      if (!error.reason && !(error instanceof DOMException)) {
        throw error;
      }

      const reason = error.reason ?? $.#REASONS[error.name] ?? "eio";

      return Type.tuple([Type.atom("error"), Type.atom(reason)]);
    }
  }

  static #error(reason) {
    return Object.assign(new Error(reason), {reason});
  }

  // Calls the method of a directory that gives the handle of an entry.
  static async #handle(directory, method, name) {
    try {
      return await directory[method](name);
    } catch (error) {
      // The browser doesn't accept the name.
      throw error instanceof TypeError ? $.#error("einval") : error;
    }
  }

  // Walks the path from the root, one component at a time, as POSIX does. Gives whether it leads to
  // a file, the OPFS handle, and the names on the way there. The handle of "/" is null while nothing
  // was written.
  static async #locate(path) {
    const absolutePath = path.startsWith("/")
      ? path
      : `${ERTS.workingDirectory}/${path}`;

    const components = absolutePath.split("/");
    const handles = [await $.#rootHandle()];
    const names = [];
    let file = false;

    for (const [index, name] of components.entries()) {
      // An empty component is one too, as only a directory can have a slash after it.
      if (file) {
        throw $.#error("enotdir");
      }

      if (name === "" || name === ".") {
        continue;
      }

      if (name === "..") {
        // The parent of "/" is "/".
        if (names.length > 0) {
          handles.pop();
          names.pop();
        }

        continue;
      }

      const directory = handles.at(-1);

      // No entry has a name with an invalid byte, and OPFS would look for one with U+FFFD in its place.
      if (directory === null || !name.isWellFormed()) {
        throw $.#error("enoent");
      }

      let handle;

      if (index === components.length - 1) {
        try {
          handle = await $.#handle(directory, "getFileHandle", name);
          file = true;
        } catch (error) {
          if (error.name !== "TypeMismatchError") {
            throw error;
          }
        }
      }

      // The error for a file that isn't the last component is the one of "enotdir".
      handles.push(
        handle ?? (await $.#handle(directory, "getDirectoryHandle", name)),
      );
      names.push(name);
    }

    return {file, handle: handles.at(-1), names};
  }

  static async #rootHandle() {
    // A page without a secure context has no navigator.storage.
    if (!navigator.storage?.getDirectory) {
      throw $.#error("enotsup");
    }

    const storage = await navigator.storage.getDirectory();

    try {
      return await storage.getDirectoryHandle($.#ROOT_NAME);
    } catch (error) {
      if (error.name === "NotFoundError") {
        return null;
      }

      throw error;
    }
  }
}

const $ = FileSystem;
