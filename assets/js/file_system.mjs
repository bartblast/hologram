"use strict";

import FileLocks from "./file_locks.mjs";

// Given by the runtime (see provideDeps()). This class is in a script of its own, and imports of
// them would put a second copy of the runtime's state in it.
let Bitstring = null;
let DroppedFileRegistry = null;
let ERTS = null;
let Type = null;

// The client's files, behind the ports of Erlang's file module. All of them are under /$hologram, so a
// path of the client is easy to tell from one of the OS:
//
//   - /$hologram/files has the app's own files. They are in the browser's private file system (OPFS), so
//     all the tabs of the origin share them.
//   - /$hologram/drops has what was dropped on the page (see DroppedFileRegistry). It's held in memory
//     and read-only.
//
// The directories above them are held in memory and read-only too, and have nothing else in them. There
// are no links anywhere.
//
// A path is given as a JS string, not empty, without null characters. A byte of a binary path that
// isn't valid UTF-8 is a lone surrogate in it (see Bitstring.toJoinableText()). A path that isn't
// absolute starts at the working directory (see ERTS.workingDirectory). The functions that read
// or change files take the one from the time of the call, as they get it before the first await.
//
// The functions give a promise of {ok, Value} or {error, Reason} terms, like the file module. Where that
// one gives only ok, the value is nil, and the port leaves it out.
//
// The functions that change files wait only for the changes that touch the same path, in all the tabs of the
// origin (see #change()). The ones that read don't wait for them (see readFile()). One whose locks the
// browser dropped runs again (see FileLocks.run()).
export default class FileSystem {
  // The names of the exceptions for a dropped file or folder that was deleted: Firefox gives an
  // AbortError for a file, and Chrome a NotFoundError.
  static #DELETED_ERRORS = ["AbortError", "NotFoundError"];

  // The directory in /$hologram with what was dropped on the page.
  static #DROPS_NAME = "drops";

  // The directory in /$hologram with the app's files.
  static #FILES_NAME = "files";

  // How long the time of a file that is in whole seconds can't show a further change, in milliseconds. It's
  // one second, and one more for a clock that is a bit off.
  static #FRESH_TIME = 2_000;

  // The most bytes a name can have, as on the usual file systems of an OS. Chrome and Firefox take longer
  // ones, and Safari doesn't.
  static #MAX_NAME_SIZE = 255;

  // The times the BEAM gives are never before 1902-01-01 00:00:00 or after 9999-12-31 23:59:59, in
  // seconds since the epoch.
  static #MAX_TIME = 253402300799;
  static #MIN_TIME = -2145916800;

  // The directory in the root of OPFS that is /$hologram/files. The page snapshots are beside it, so the
  // app can't reach them. The first write makes it, and until then /$hologram/files is empty.
  static #OPFS_NAME = "hologram_files";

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

  // The only directory in "/".
  static #TOP_NAME = "$hologram";

  // Settles after the last change of the working directory.
  static #workingDirectoryChange = Promise.resolve();

  // Rejects with the browser's error for the File of a dropped file that can't be read.
  static async checkReadable(file) {
    if (file.size > 0) {
      await file.slice(0, 1).arrayBuffer();

      return;
    }

    // Chrome gives the size 0 for a deleted file, and no error for a part of it. In Firefox a file with the
    // size 0 can have grown to any size since the drop, so only the first chunk is read.
    const reader = file.stream().getReader();

    try {
      await reader.read();
    } catch {
      await $.throwReadError(file);
    } finally {
      reader.cancel().catch(() => {});
    }
  }

  // Removes a directory, which has to be empty.
  static deleteDirectory(path) {
    const {workingDirectory} = ERTS;

    return $.#change({exclusive: [path]}, async (whileLocked, absolutePath) => {
      const entry = await $.#locateEntry(absolutePath);

      // The BEAM gives an error of its own for a working directory that has entries.
      const notEmptyReason =
        `/${entry.names.join("/")}` === workingDirectory ? "einval" : "eexist";

      if (entry.special) {
        // What is before ".." has an entry, the one that the path goes through.
        const reasons = {"/": "ebusy", ".": "einval", "..": notEmptyReason};

        throw $.#error(reasons[entry.special]);
      }

      const {directory, kind} = await $.#findDeletable(entry);

      if (kind === "file") {
        throw $.#error("enotdir");
      }

      const handle = await $.#handle(
        directory,
        "getDirectoryHandle",
        entry.name,
      );

      // Looked up here, as Safari gives an UnknownError for a directory with entries.
      const {done: isEmpty} = await handle.keys().next();

      if (!isEmpty) {
        throw $.#error(notEmptyReason);
      }

      await whileLocked(() => directory.removeEntry(entry.name));

      return Type.nil();
    });
  }

  // Removes a file.
  static deleteFile(path) {
    return $.#change({exclusive: [path]}, async (whileLocked, absolutePath) => {
      const entry = await $.#locateEntry(absolutePath);

      if (entry.special) {
        throw $.#error("eperm");
      }

      const {directory, kind} = await $.#findDeletable(entry);

      if (kind === "directory") {
        throw $.#error("eperm");
      }

      // Only a directory can have a slash after it.
      if (entry.trailingSlash) {
        throw $.#error("enotdir");
      }

      await whileLocked(() => directory.removeEntry(entry.name));

      return Type.nil();
    });
  }

  // Gives the file_info record of a file or a directory, with the times in seconds since the epoch.
  // The browser gives only the time a file was last modified, in OPFS and for a dropped file, and no
  // time for a directory, which gets the epoch.
  static info(path) {
    const absolutePath = $.#absolutePath(path);

    return $.#attempt(async () => {
      const {file, lastModified, names, size} = await $.#status(absolutePath);
      const readOnly = names[1] !== $.#FILES_NAME;
      const mode = file ? 0o100644 : 0o40755;

      const seconds = Math.floor(lastModified / 1000);

      const time = Type.integer(
        Math.min($.#MAX_TIME, Math.max($.#MIN_TIME, seconds)),
      );

      return Type.tuple([
        Type.atom("file_info"),
        Type.integer(size),
        Type.atom(file ? "regular" : "directory"),
        Type.atom(readOnly ? "read" : "read_write"),
        // The times of the last access, modification and change.
        time,
        time,
        time,
        // The mode, without the write permission of the owner when it's read-only.
        Type.integer(readOnly ? mode & ~0o200 : mode),
        // The number of links.
        Type.integer(1),
        // The two device numbers, the inode, the user id and the group id.
        ...Array(5).fill(Type.integer(0)),
      ]);
    });
  }

  // Whether the browser's error is the one for a dropped file or folder that was deleted.
  static isDeletedError(error) {
    return $.#DELETED_ERRORS.includes(error.name);
  }

  // Gives the names of the entries of a directory, as charlists, in no particular order.
  static listDirectory(path) {
    return $.#attempt(async () => {
      const {file, handle} = await $.#locate(path);

      if (file) {
        throw $.#error("enotdir");
      }

      const directory = await $.#open(handle);
      const names = [];

      for await (const name of directory.keys()) {
        names.push(Type.charlist(name));
      }

      return Type.list(names);
    });
  }

  // Makes a directory. The one it's in has to be there.
  static makeDirectory(path) {
    return $.#change({create: [path]}, async (whileLocked, absolutePath) => {
      const entry = await $.#locateEntry(absolutePath);

      if (entry.special) {
        throw $.#error("eexist");
      }

      $.#checkName(entry);

      const kind = await $.#entryKind(
        await $.#open(entry.directory),
        entry.name,
      );

      // Also in a read-only place, as on Linux, so mkdir_p can go through the directories above the app's
      // files.
      if (kind) {
        throw $.#error("eexist");
      }

      $.#checkWritable(entry);

      const directory = await $.#open(entry.directory, {
        create: true,
        whileLocked,
      });

      await whileLocked(() =>
        $.#handle(directory, "getDirectoryHandle", entry.name, {create: true}),
      );

      return Type.nil();
    });
  }

  // Opens a file for reading its parts, or with directory a directory, whose content can't be read. Gives
  // {ok, OpenFile}, where OpenFile is the JS object (see OpenFile). Its class and DroppedFileReader are in
  // a script of their own, which only the code that opens files loads, and come through the runtime, so
  // the two scripts can be defined in any order.
  static openFile(path, {directory = false} = {}) {
    const absolutePath = $.#absolutePath(path);

    return $.#attempt(async () => {
      const {file, handle, names} = await $.#locate(absolutePath);

      // Without the directories that the path only went through, as they can be deleted in the meantime.
      const directPath = `/${names.join("/")}`;

      if (file && directory) {
        throw $.#error("enotdir");
      }

      if (!file && !directory) {
        throw $.#error("eisdir");
      }

      const isDropped = names[1] === $.#DROPS_NAME;

      if (!file) {
        await handle.checkFolder?.();
      } else if (isDropped) {
        // A browser can give a File for a deleted file too, and only a read shows that it can't be read.
        await $.#readDroppedNow(handle, $.#checkDroppedFile);
      }

      const readAt = async (from, to) => {
        if (!file) {
          throw $.#error("eisdir");
        }

        if (!isDropped) {
          return $.#readCurrent(directPath, handle, (content) =>
            content.slice(from, to).arrayBuffer(),
          );
        }

        return $.#readDroppedNow(handle, async (content) => {
          const part = await $.#readDroppedFile(content.slice(from, to));

          // Chrome can give an empty part for a file that was deleted.
          if (part.byteLength === 0) {
            await $.#checkDroppedFile(content);
          }

          return part;
        });
      };

      const {DroppedFileReader, OpenFile} = ERTS.openFileClasses;

      const reader =
        file && isDropped
          ? new DroppedFileReader({
              checkReadable: $.checkReadable,
              getFile: () => handle.getFile(),
              isDeletedError: $.isDeletedError,
              throwReadError: $.throwReadError,
            })
          : null;

      return new OpenFile({
        close: () => reader?.close(),
        error: $.#error,
        guard: $.#guard,
        info: () => $.info(directPath),
        read: reader
          ? (from, to) => $.#readDropped(() => reader.read(from, to))
          : readAt,
        readAt,
        size: async () => (await $.#status(directPath)).size,
      });
    });
  }

  // Gives the class the runtime's classes it uses, before its first use.
  static provideDeps(deps) {
    ({Bitstring, DroppedFileRegistry, ERTS, Type} = deps);
  }

  // Gives the content of a file as a whole, never a part of an old and a part of a new one (see
  // #readCurrent() and #readDroppedNow()).
  static readFile(path) {
    const absolutePath = $.#absolutePath(path);

    return $.#attempt(async () => {
      const {handle, names} = await $.#locateFile(absolutePath);

      const buffer =
        names[1] === $.#DROPS_NAME
          ? await $.#readDroppedNow(handle, $.#readDroppedFile)
          : await $.#readCurrent(absolutePath, handle, (file) =>
              file.arrayBuffer(),
            );

      return Bitstring.fromBytes(new Uint8Array(buffer));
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

  // Throws the error for a File whose stream failed. Chrome and Firefox give the same TypeError for every
  // cause, and only another way to read the file tells which one it is.
  static async throwReadError(file) {
    // The whole file is read only when its size is 0, as Chrome gives no error for a part of it then.
    await (file.size === 0 ? file : file.slice(0, 1)).arrayBuffer();

    throw new DOMException("The stream failed", "NotReadableError");
  }

  // Replaces the content of a file with the bytes, or makes the file when it's missing. A write that fails
  // leaves the file as it was, and doesn't leave a new one.
  //
  // With append, the bytes go after the old content. With keep, they go over the start of it, and what is
  // after them stays. With exclusive, a file that is there is an error. With compressed, the file gets the
  // bytes compressed with gzip.
  static writeFile(
    path,
    bytes,
    {append = false, compressed = false, exclusive = false, keep = false} = {},
  ) {
    // Whether the operation made the file, and it's still without its content. When the locks are lost then,
    // the next run finds the file there.
    let isMade = false;

    return $.#change({exclusive: [path]}, async (whileLocked, absolutePath) => {
      const entry = await $.#locateEntry(absolutePath);

      if (entry.special) {
        throw $.#error(exclusive ? "eexist" : "eisdir");
      }

      // As on Linux, where a path that ends with a slash can't be the one of a new file either.
      if (entry.trailingSlash) {
        throw $.#error("eisdir");
      }

      $.#checkName(entry);

      const currentDirectory = await $.#open(entry.directory);
      let kind = await $.#entryKind(currentDirectory, entry.name);

      if (isMade) {
        // Another tab could have written to the file in the meantime, or replaced it.
        isMade =
          kind === "file" &&
          (await $.#isEmptyFile(currentDirectory, entry.name));

        // The file is still the one of the earlier run, so for this one it isn't there yet.
        if (isMade) {
          kind = null;
        }
      }

      if (kind && exclusive) {
        throw $.#error("eexist");
      }

      if (kind === "directory") {
        throw $.#error("eisdir");
      }

      // Linux too gives the errors for what is there before the one for a read-only place.
      $.#checkWritable(entry);

      const directory = await $.#open(entry.directory, {
        create: true,
        whileLocked,
      });

      const handle = await whileLocked(() =>
        $.#handle(directory, "getFileHandle", entry.name, {create: true}),
      );

      isMade = !kind;

      try {
        await $.#writeEntry(
          handle,
          {append, keep, whileLocked},
          async (writable) =>
            $.#writeBytes(writable, compressed ? await $.#gzip(bytes) : bytes),
        );
      } catch (error) {
        if (isMade) {
          try {
            await whileLocked(() => directory.removeEntry(entry.name));
            isMade = false;
          } catch {
            // The error to give is the one of the write.
          }
        }

        throw error;
      }

      return Type.nil();
    });
  }

  static #absolutePath(path) {
    return path.startsWith("/") ? path : `${ERTS.workingDirectory}/${path}`;
  }

  // Calls a method of the Entries API, which takes callbacks, and gives a promise.
  static #callEntry(target, method, ...args) {
    return new Promise((resolve, reject) =>
      target[method](...args, resolve, reject),
    );
  }

  // Runs an operation that changes files, with whileLocked() (see #withLocks()) and the absolute paths, first
  // the ones of the folders to create. OPFS can't check what is there and change it in one step, so the
  // operation holds the locks of its paths, and no other change of them, of this tab or another one, runs in
  // the meantime. The changes of a tab that touch the same path run in the order of the calls. An operation
  // must not ask for locks itself, as it could wait for its own.
  static #change({create = [], exclusive = []}, operation) {
    const absolutePaths = (paths) => paths.map((path) => $.#absolutePath(path));

    const locked = {
      create: absolutePaths(create),
      exclusive: absolutePaths(exclusive),
    };

    return $.#attempt(() =>
      $.#withLocks(locked, (whileLocked) =>
        operation(whileLocked, ...locked.create, ...locked.exclusive),
      ),
    );
  }

  static #changeWorkingDirectory(path) {
    return $.#attempt(async () => {
      const {file, handle, names} = await $.#locate(path);

      if (file) {
        throw $.#error("enotdir");
      }

      await handle.checkFolder?.();

      const newPath = `/${names.join("/")}`;
      ERTS.workingDirectoryChangeHook?.(newPath);
      ERTS.workingDirectory = newPath;

      return Type.charlist(newPath);
    });
  }

  // Throws "enoent" for a dropped file that was deleted, and the browser's error for one that can't be read
  // for another reason. Firefox still gives a File for a deleted file, with the size and time from the drop,
  // and so does Chrome for one without an entry, with the size 0. Only reading it fails.
  static #checkDroppedFile(file) {
    return $.#readDropped(() => $.checkReadable(file));
  }

  // Throws "enoent" for a dropped folder that was deleted. The entry from the drop is kept, so only reading
  // the folder shows it. The first batch of its entries is enough.
  static async #checkDroppedFolder(folder) {
    try {
      await $.#readEntries(folder.createReader());
    } catch (error) {
      // A folder that can't be read for another reason, like its permissions, is there.
      if (!(error instanceof DOMException)) {
        throw error;
      }
    }
  }

  // Throws unless an entry can have the name (see #locateEntry()).
  static #checkName({name}) {
    if ($.#isTooLong(name)) {
      throw $.#error("enametoolong");
    }

    // OPFS would take an invalid byte as U+FFFD.
    if (!name.isWellFormed()) {
      throw $.#error("einval");
    }
  }

  // Throws unless an entry (see #locateEntry()) is one that the app can change, whether it exists or not.
  // Only what is inside /$hologram/files is.
  static #checkWritable({names}) {
    // "/" and what is in it belong to another user, as on an OS.
    if (names[0] !== $.#TOP_NAME) {
      throw $.#error("eacces");
    }

    if (names[1] !== $.#FILES_NAME || names.length === 2) {
      throw $.#error("erofs");
    }

    // A change without locks could break the one of another tab.
    if (!navigator.locks) {
      throw $.#error("enotsup");
    }
  }

  static #attempt(operation) {
    return $.#guard(async () =>
      Type.tuple([Type.atom("ok"), await operation()]),
    );
  }

  // Gives the handle of a dropped file or folder, or of one inside a dropped folder. A file is given
  // as an entry or as a File (see DroppedFileRegistry). An entry reads the content the file has now, but
  // its size and time can stay the ones from the drop, as in Firefox.
  static #droppedHandle(value) {
    if (value.isDirectory) {
      return $.#folderHandle(value);
    }

    return {
      getFile: value.isFile
        ? () => $.#callEntry(value, "file")
        : async () => value,
      isFile: true,
    };
  }

  // Gives the handle of /$hologram/drops. Each thing dropped is in a directory of its own there, named
  // by its id.
  static #dropsHandle() {
    const {entries} = DroppedFileRegistry;

    return $.#memoryHandle({
      get: (id) => {
        const value = entries.get(id);

        return (
          value &&
          $.#memoryHandle(
            new Map([
              [DroppedFileRegistry.pathName(value), $.#droppedHandle(value)],
            ]),
          )
        );
      },
      keys: () => entries.keys(),
    });
  }

  // Gives "file", "directory" or null, when the directory has no entry with the name.
  static async #entryKind(directory, name) {
    try {
      await $.#handle(directory, "getFileHandle", name);

      return "file";
    } catch (error) {
      if (error.name === "TypeMismatchError") {
        return "directory";
      }

      if ($.#isMissingError(error)) {
        return null;
      }

      throw error;
    }
  }

  static #error(reason) {
    return Object.assign(new Error(reason), {reason});
  }

  // Gives the handle of /$hologram/files. OPFS is used only once the handle is opened (see #open()), as
  // the directory is there without OPFS too. With create, opening it makes the directory in OPFS, through
  // whileLocked() (see #withLocks()).
  static #filesHandle() {
    return {
      open: async ({create = false, whileLocked = (call) => call()} = {}) => {
        // A page without a secure context has no navigator.storage.
        if (!navigator.storage?.getDirectory) {
          throw $.#error("enotsup");
        }

        const storage = await navigator.storage.getDirectory();

        try {
          return await whileLocked(() =>
            storage.getDirectoryHandle($.#OPFS_NAME, {create}),
          );
        } catch (error) {
          if (error.name === "NotFoundError") {
            return $.#memoryHandle(new Map());
          }

          throw error;
        }
      },
    };
  }

  // Gives the opened directory of an entry (see #locateEntry()) that is to be removed, and its kind. Throws
  // when it isn't there, or can't be changed.
  static async #findDeletable(entry) {
    // Linux too gives the error for a read-only place first here, but the one for the permissions, as in "/",
    // only for what is there. Nothing else than $hologram is in "/", so the lookup gives the error.
    if (entry.names[0] === $.#TOP_NAME) {
      $.#checkWritable(entry);
    }

    const directory = await $.#open(entry.directory);
    const kind = await $.#entryKind(directory, entry.name);

    if (!kind) {
      throw $.#error("enoent");
    }

    return {directory, kind};
  }

  // Gives the entries of a dropped folder.
  static async #folderEntries(folder) {
    const reader = folder.createReader();
    const entries = [];
    let batch;

    // The browser gives the entries in batches, and an empty one after the last.
    do {
      batch = await $.#readEntries(reader);
      entries.push(...batch);
    } while (batch.length > 0);

    return entries;
  }

  // Gives the handle of a dropped folder, or of one inside it, from its FileSystemDirectoryEntry. The
  // methods of the entry fail with the same exceptions as the ones of an OPFS handle.
  static #folderHandle(folder) {
    const getHandle = async (name, handleMethod, entryMethod) => {
      // The Entries API doesn't have to accept a backslash, though a name can have one outside Windows.
      if (name.includes("\\")) {
        const entries = await $.#folderEntries(folder);

        const handles = new Map(
          entries.map((entry) => [entry.name, $.#droppedHandle(entry)]),
        );

        return $.#memoryHandle(handles)[handleMethod](name);
      }

      return $.#droppedHandle(
        await $.#callEntry(folder, entryMethod, name, {}),
      );
    };

    return {
      checkFolder: () => $.#checkDroppedFolder(folder),
      getDirectoryHandle: (name) =>
        getHandle(name, "getDirectoryHandle", "getDirectory"),
      getFileHandle: (name) => getHandle(name, "getFileHandle", "getFile"),
      keys: async function* () {
        yield* (await $.#folderEntries(folder)).map(({name}) => name);
      },
    };
  }

  // Gives the term the operation gives, or the {error, Reason} of the file system's error it throws.
  static async #guard(operation) {
    try {
      return await operation();
    } catch (error) {
      // An error of our own code isn't one of the file system.
      if (!error.reason && !(error instanceof DOMException)) {
        throw error;
      }

      const reason = error.reason ?? $.#REASONS[error.name] ?? "eio";

      return Type.tuple([Type.atom("error"), Type.atom(reason)]);
    }
  }

  // Gives the bytes compressed with gzip.
  static async #gzip(bytes) {
    // Firefox has it since version 113, and can write files since 111.
    if (!globalThis.CompressionStream) {
      throw $.#error("enotsup");
    }

    const stream = new Response(bytes).body.pipeThrough(
      new CompressionStream("gzip"),
    );

    return new Uint8Array(await new Response(stream).arrayBuffer());
  }

  // Calls the method of a directory that gives the handle of an entry. The options are the ones of OPFS.
  // Nothing is awaited before the call, as whileLocked() needs it (see FileLocks.run()).
  static async #handle(directory, method, name, options) {
    try {
      // No entry has a name with an invalid byte, and OPFS would look for one with U+FFFD in its place.
      if (!name.isWellFormed()) {
        throw $.#error("enoent");
      }

      return await directory[method](name, options);
    } catch (error) {
      // The browser doesn't accept the name.
      const isRefused = error instanceof TypeError;

      // Only a name that leads nowhere is too long, as a dropped file can have a longer one, when the
      // user's OS allows it.
      if ((isRefused || $.#isMissingError(error)) && $.#isTooLong(name)) {
        // In a dropped folder that was deleted, no name is found.
        await directory.checkFolder?.();

        throw $.#error("enametoolong");
      }

      throw isRefused ? $.#error("einval") : error;
    }
  }

  static async #isEmptyFile(directory, name) {
    const handle = await $.#handle(directory, "getFileHandle", name);
    const {size} = await handle.getFile();

    return size === 0;
  }

  // Tells whether the error is the one for an entry that isn't there, of the browser or our own.
  static #isMissingError(error) {
    return error.name === "NotFoundError" || error.reason === "enoent";
  }

  static #isTooLong(name) {
    // A lone surrogate stands for one byte.
    const text = name.replace(/\p{Surrogate}/gu, "?");

    return new TextEncoder().encode(text).length > $.#MAX_NAME_SIZE;
  }

  // Walks the path from the root, one component at a time, as POSIX does. Gives whether it leads to
  // a file, the handle, and the names on the way there. The handle of what's in /$hologram/files is the
  // one of OPFS. Any other is an object with the same methods for reading, but the one of
  // /$hologram/files itself has them only once it's opened (see #open()).
  static async #locate(path) {
    const components = $.#absolutePath(path).split("/");
    // The handles of the names, so "/" has none here.
    const handles = [];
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
        // The parent of a directory that is gone can't be reached through it.
        await handles.at(-1)?.checkFolder?.();

        // The parent of "/" is "/".
        handles.pop();
        names.pop();

        continue;
      }

      const directory = await $.#open(handles.at(-1) ?? $.#rootHandle());

      if (index === components.length - 1) {
        const entry = await $.#lookUp(directory, name);

        file = entry.file;
        handles.push(entry.handle);
      } else {
        // The error for a file here is the one of "enotdir".
        handles.push(await $.#handle(directory, "getDirectoryHandle", name));
      }

      names.push(name);
    }

    return {file, handle: handles.at(-1) ?? $.#rootHandle(), names};
  }

  // Walks an absolute path up to its last component, which doesn't have to exist, for an operation that
  // changes it. Gives the handle of the directory it's in, still to be opened (see #open()), its name,
  // the names from the root with its own, and whether the path ends with a slash. The name isn't checked
  // yet (see #checkName()).
  //
  // A path that ends with "." or "..", or is "/", leads to a directory but doesn't name it, and each
  // operation has an error of its own for that. It's walked as a whole, and gives that last component as
  // special, in place of the directory and the name.
  static async #locateEntry(path) {
    const components = path.split("/");
    const index = components.findLastIndex((component) => component !== "");
    const name = index === -1 ? "/" : components[index];
    const trailingSlash = index < components.length - 1;

    if (["/", ".", ".."].includes(name)) {
      const {handle, names} = await $.#locate(path);

      await handle.checkFolder?.();

      return {names, special: name, trailingSlash};
    }

    // The slash at the end makes a file there an error.
    const {handle, names} = await $.#locate(
      `${components.slice(0, index).join("/")}/`,
    );

    await handle.checkFolder?.();

    return {directory: handle, name, names: [...names, name], trailingSlash};
  }

  // Does the same as #locate(), for a path that has to lead to a file.
  static async #locateFile(path) {
    const location = await $.#locate(path);

    if (!location.file) {
      throw $.#error("eisdir");
    }

    return location;
  }

  // Gives the paths to lock for an absolute path, as FileLocks takes them: in own the one it leads to, and in
  // passed the folders it only goes through, like "b" in "b/../c.txt". There's none in own when it
  // leads outside the app's files, or to their folder, as nothing can be changed there. What it goes through
  // still counts then, so the operation waits for an earlier one that makes or deletes one of those folders,
  // and gives the right error.
  //
  // Only the text of the path is used, as what's there can change until the locks are taken. There are no
  // links, so wherever the walk of #locate() works, it leads to the same names.
  static #lockPath(path) {
    const names = [];
    const passed = [];

    // Gives the names in the folder of the app's files.
    const fileNames = () =>
      names[0] === $.#TOP_NAME && names[1] === $.#FILES_NAME
        ? names.slice(2)
        : [];

    for (const component of path.split("/")) {
      if (component === "..") {
        passed.push(fileNames());
        names.pop();
      } else if (component !== "" && component !== ".") {
        names.push(component);
      }
    }

    const own = fileNames();

    return {
      own: own.length > 0 ? [own] : [],
      passed: passed.filter(({length}) => length > 0),
    };
  }

  // Gives the handle of an entry that can be a file or a directory, and whether it's a file.
  static async #lookUp(directory, name, {isRepeated = false} = {}) {
    try {
      const handle = await $.#handle(directory, "getFileHandle", name);

      return {file: true, handle};
    } catch (error) {
      if (error.name !== "TypeMismatchError") {
        throw error;
      }
    }

    try {
      const handle = await $.#handle(directory, "getDirectoryHandle", name);

      return {file: false, handle};
    } catch (error) {
      // The directory was replaced with a file between the two lookups.
      if (error.name === "TypeMismatchError" && !isRepeated) {
        return $.#lookUp(directory, name, {isRepeated: true});
      }

      throw error;
    }
  }

  // Gives the handle of a directory held in memory, from a map of the handles of its entries.
  static #memoryHandle(entries) {
    const getHandle = async (name, isFile) => {
      const handle = entries.get(name);

      if (!handle) {
        throw $.#error("enoent");
      }

      if (Boolean(handle.isFile) !== isFile) {
        throw new DOMException("", "TypeMismatchError");
      }

      return handle;
    };

    return {
      getDirectoryHandle: (name) => getHandle(name, false),
      getFileHandle: (name) => getHandle(name, true),
      keys: () => entries.keys(),
    };
  }

  // Gives the handle of a directory whose entries can be used. Only the one of /$hologram/files has to be
  // looked up for that, and the options are for it (see #filesHandle()).
  static async #open(handle, options) {
    return handle.open ? handle.open(options) : handle;
  }

  // Gives what the function reads from the File of a file of OPFS. A read doesn't wait for the changes of
  // files, unless it couldn't notice one (see #readUnchanged()). When one changed the file in the meantime,
  // it's read once more, from the start of its path, while no change of the file or of a folder above it
  // runs.
  static async #readCurrent(absolutePath, handle, read) {
    return (
      (await $.#readUnchanged(handle, read)) ??
      (await $.#withLocks({shared: [absolutePath]}, async (whileLocked) => {
        const {handle: currentHandle} = await $.#locateFile(absolutePath);
        const content = await read(await currentHandle.getFile());

        // Without the locks, a change could have got in the way of this read too.
        return whileLocked(() => content);
      }))
    );
  }

  // Runs an operation that reads a dropped file. Throws "enoent" when the file was deleted.
  static async #readDropped(operation) {
    try {
      return await operation();
    } catch (error) {
      throw $.isDeletedError(error) ? $.#error("enoent") : error;
    }
  }

  // Gives the content of a dropped file, or of a part of it.
  static #readDroppedFile(blob) {
    return $.#readDropped(() => blob.arrayBuffer());
  }

  // Gives what the function reads from the File of a dropped file. Chrome can't read a File when the file was
  // changed after it was given, as a log can be at any time, so the read is tried once more with a new one.
  static async #readDroppedNow(handle, read) {
    try {
      return await read(await handle.getFile());
    } catch (error) {
      if (error.name !== "NotReadableError") {
        throw error;
      }

      return read(await handle.getFile());
    }
  }

  // Gives the next batch of a dropped folder's entries. Firefox gives an InvalidStateError for any folder
  // it can't list, so there a folder without read permission counts as deleted too.
  static async #readEntries(reader) {
    try {
      return await $.#callEntry(reader, "readEntries");
    } catch (error) {
      throw error.name === "InvalidStateError" || $.isDeletedError(error)
        ? $.#error("enoent")
        : error;
    }
  }

  // Gives what the function reads from the File of a file of OPFS, or null when the file changed before the
  // read was done, or a change could go unnoticed.
  static async #readUnchanged(handle, read) {
    try {
      const file = await handle.getFile();
      // Taken before the read, as the time of a File in Safari is always the one the file has now.
      const {lastModified, size} = file;

      // Safari gives the time in whole seconds, so another change in the same second wouldn't show.
      const isFresh =
        lastModified % 1000 === 0 && Date.now() - lastModified < $.#FRESH_TIME;

      // A new file is empty until its first write is done.
      if (isFresh || size === 0) {
        return null;
      }

      const content = await read(file);

      // Chrome and Firefox fail to read a file that was replaced, but Safari gives the new content, cut to
      // the old size.
      const current = await handle.getFile();

      return current.lastModified === lastModified && current.size === size
        ? content
        : null;
    } catch (error) {
      if (!(error instanceof DOMException)) {
        throw error;
      }

      // When the file didn't change, the next read fails too, and gives the error.
      return null;
    }
  }

  // Gives the handle of "/".
  static #rootHandle() {
    const top = $.#memoryHandle(
      new Map([
        [$.#DROPS_NAME, $.#dropsHandle()],
        [$.#FILES_NAME, $.#filesHandle()],
      ]),
    );

    return $.#memoryHandle(new Map([[$.#TOP_NAME, top]]));
  }

  // Gives whether the path leads to a file, the names on the way there, and the size and the modification
  // time, which are 0 for a directory.
  static async #status(path) {
    const status = await $.#statusOnce(path);

    // Chrome and Safari can give an empty File for a file that was removed, or replaced with a directory,
    // after it was looked up. So an empty one is looked up once more, and that answer counts.
    return status.file && status.size === 0 && status.names[1] === $.#FILES_NAME
      ? $.#statusOnce(path)
      : status;
  }

  static async #statusOnce(path) {
    const {file, handle, names} = await $.#locate(path);

    if (!file) {
      await handle.checkFolder?.();

      return {file, lastModified: 0, names, size: 0};
    }

    const content = await handle.getFile();

    if (names[1] === $.#DROPS_NAME) {
      try {
        await $.#checkDroppedFile(content);
      } catch (error) {
        // A file that can't be read for another reason, like its permissions, is there.
        if (!(error instanceof DOMException)) {
          throw error;
        }
      }
    }

    const {lastModified, size} = content;

    return {file, lastModified, names, size};
  }

  // Runs an operation with the locks of the absolute paths (see FileLocks.run()), and with whileLocked(), which
  // it makes each call through that other tabs can see. The folders that a path only goes through are shared
  // (see #lockPath()).
  //
  // Without OPFS or locks nothing can be changed, but the operation still runs, as it finds the error to
  // give (see #checkWritable() and #filesHandle()), and a file can be read without locks.
  static async #withLocks(
    {create = [], exclusive = [], shared = []},
    operation,
  ) {
    if (!navigator.storage?.getDirectory || !navigator.locks) {
      return operation((call) => call());
    }

    const passed = [];

    const lockPaths = (paths) =>
      paths.flatMap((path) => {
        const lockPath = $.#lockPath(path);

        passed.push(...lockPath.passed);

        return lockPath.own;
      });

    const locks = {
      create: lockPaths(create),
      exclusive: lockPaths(exclusive),
      shared: lockPaths(shared),
    };

    locks.shared.push(...passed);

    return FileLocks.run(locks, operation);
  }

  // Writes the bytes to a writable of OPFS.
  static async #writeBytes(writable, bytes) {
    // Safari writes the whole buffer of an array that is only a part of it, so such a part is copied.
    const isWhole = bytes.byteLength === bytes.buffer.byteLength;

    try {
      await writable.write(isWhole ? bytes : bytes.slice());
    } catch (error) {
      // Chrome can give an AbortError in place of a QuotaExceededError.
      throw error.name === "AbortError" ? $.#error("enospc") : error;
    }
  }

  // Writes a file of OPFS. The function gets the writable and writes the content to it, after the old
  // content with append, and over the start of it with keep. The browser replaces the old content only when
  // the writable closes, so a write that fails leaves it as it was.
  static async #writeEntry(handle, {append, keep, whileLocked}, fill) {
    let writable;

    try {
      // Safari has it since version 26.
      if (!handle.createWritable) {
        throw $.#error("enotsup");
      }

      // Without the locks, the old content would be copied for nothing.
      writable = await whileLocked(() =>
        handle.createWritable({keepExistingData: append || keep}),
      );

      if (append) {
        const {size} = await handle.getFile();
        await writable.seek(size);
      }

      await fill(writable);
      await whileLocked(() => writable.close());
    } catch (error) {
      // The error to give is the first one, not one of the cleanup.
      await writable?.abort().catch(() => {});

      throw error;
    }
  }
}

const $ = FileSystem;
