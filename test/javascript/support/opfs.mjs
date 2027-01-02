"use strict";

// The browser's private file system (OPFS), held in memory. The compiled code runner loads this file, so
// it must not import jsdom, chai, sinon or helpers.mjs, which are slow to load.

import {File as NodeFile} from "node:buffer";
import {readdirSync, readFileSync, statSync} from "node:fs";
import {join} from "node:path";

// How much of a file its stream gives at a time.
const CHUNK_SIZE = 65_536;

// Neither jsdom nor node has OPFS. This one behaves like Chrome's. The root directory is held in memory: a read
// finds the files the test put in it, and a write commits when it closes, or, with commits held, when the
// test settles it. A file is a string, a byte array or a File, by its name, and a directory is a Map of
// its own entries. A file that was written or read is a File. As in the browser, a handle is only a
// path, so it finds what is there when it's used.
//
// A File from getFile() can't be read any more once the file was replaced. With readReplacedFiles, such a
// read gives the new content cut to the old size, as in Safari. The File's modification time is then, as
// there too, the one the file has now, in whole seconds. With allowBackslash, a name can have a
// backslash, as in Firefox and Safari.
//
// With foldCase, names that differ only in case are one entry, and with foldComposition, names that differ
// only in how their letters are composed. Safari on macOS does both. An entry keeps the name it was made with.
//
// With droppableLocks, the locks are the stand-in's own, and dropLocks() takes them away from the page, as
// Safari does (see lockManager()).
export function installOpfs({
  allowBackslash = false,
  droppableLocks = false,
  foldCase = false,
  foldComposition = false,
  holdCommits = false,
  readReplacedFiles = false,
} = {}) {
  const opfs = {
    commits: [],
    files: new Map(),
    heldCommits: [],
    writables: [],
  };

  // The paths of the files that have an open writable, one for each writable.
  const openPaths = [];

  const foldName = (name) => {
    const decompose = (text) =>
      foldComposition ? text.normalize("NFD") : text;

    if (!foldCase) {
      return decompose(name);
    }

    // Before the uppercasing too, as that makes a letter of some combining marks, which then keep their place.
    return decompose(decompose(name.toLowerCase()).toUpperCase());
  };

  // Gives the name that the entry was made with, or the given one when there's no such entry.
  const storedName = (entries, name) => {
    if (entries.has(name) || !(foldCase || foldComposition)) {
      return name;
    }

    const folded = foldName(name);

    return (
      Array.from(entries.keys()).find((key) => foldName(key) === folded) ?? name
    );
  };

  // Gives the entries of the directory at the path, which is a list of names.
  const entriesAt = (path) =>
    path.reduce((entries, name) => {
      const entry = entries.get(storedName(entries, name));

      if (entry === undefined) {
        throw notFoundError();
      }

      if (!(entry instanceof Map)) {
        throw typeMismatchError();
      }

      return entry;
    }, opfs.files);

  // Gives the File at the path. What the test put there as a string or a byte array is made a File
  // first, so that the file keeps its modification time between two calls.
  const fileAt = (directoryPath, givenName) => {
    const entries = entriesAt(directoryPath);
    const name = storedName(entries, givenName);
    const entry = entries.get(name);

    if (entry === undefined) {
      throw notFoundError();
    }

    if (entry instanceof Map) {
      throw typeMismatchError();
    }

    if (!(entry instanceof NodeFile)) {
      entries.set(name, new NodeFile([entry], name));
    }

    return entries.get(name);
  };

  // Gives the File that getFile() gives for the stored one.
  const snapshotFile = (directoryPath, name) => {
    const stored = fileAt(directoryPath, name);

    const file = new NodeFile([stored], name, {
      lastModified: stored.lastModified,
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      type: stored.type,
    });

    // Gives the part of the file to read now.
    const currentPart = (part, start, end) => {
      const current = fileAt(directoryPath, name);

      if (current === stored) {
        return part;
      }

      if (!readReplacedFiles) {
        throw new DOMException("File was replaced", "NotReadableError");
      }

      return current.slice(start, end);
    };

    // Makes the reads of the blob go through currentPart(). The part is the one of the stored file that
    // the blob is for, from start to end.
    const guard = (blob, part, start, end) => {
      const read = async () => currentPart(part, start, end).arrayBuffer();

      return Object.assign(blob, {
        arrayBuffer: read,
        bytes: async () => new Uint8Array(await read()),
        slice: (from = 0, to = blob.size, type = "") => {
          const first = sliceIndex(from, blob.size);
          const last = Math.max(first, sliceIndex(to, blob.size));
          const newPart = part.slice(first, last, type);

          return guard(
            newPart.slice(0, newPart.size, type),
            newPart,
            start + first,
            start + last,
          );
        },
        stream: () => {
          let position = 0;

          return new ReadableStream(
            {
              pull: async (controller) => {
                const chunk = await currentPart(part, start, end)
                  .slice(position, position + CHUNK_SIZE)
                  .arrayBuffer();

                if (chunk.byteLength === 0) {
                  controller.close();
                } else {
                  position += chunk.byteLength;
                  controller.enqueue(new Uint8Array(chunk));
                }
              },
            },
            // Nothing is read ahead, so a test can change the file between two chunks.
            {highWaterMark: 0},
          );
        },
        text: async () => new TextDecoder().decode(await read()),
      });
    };

    if (readReplacedFiles) {
      Object.defineProperty(file, "lastModified", {
        get: () => {
          const entries = entriesAt(directoryPath);
          const entry = entries.get(storedName(entries, name));
          const isFile = entry !== undefined && !(entry instanceof Map);
          const {lastModified} = isFile ? fileAt(directoryPath, name) : stored;

          return Math.floor(lastModified / 1000) * 1000;
        },
      });
    }

    return guard(file, stored, 0, stored.size);
  };

  const openWritable = async (directoryPath, name, keepExistingData) => {
    const stored = fileAt(directoryPath, name);
    const path = [...directoryPath, name];

    openPaths.push(path);

    let content = new Uint8Array(0);
    // Closing a writable that kept the data and changed nothing keeps the modification time too.
    let isChanged = !keepExistingData;
    let isOpen = true;
    let position = 0;
    let queue = Promise.resolve();

    // Runs the operations one after another, also when the caller doesn't wait for them.
    const enqueue = (operation) => {
      const result = queue.then(() => {
        if (!isOpen) {
          throw new TypeError("The writable is closed");
        }

        return operation();
      });

      // A failed operation ends the writable, and nothing is committed.
      queue = result.catch(end);

      return result;
    };

    const release = () => openPaths.splice(openPaths.indexOf(path), 1);

    const end = () => {
      if (isOpen) {
        isOpen = false;
        release();
      }
    };

    const resize = (size) => {
      const resized = new Uint8Array(size);

      resized.set(content.subarray(0, size));
      content = resized;
    };

    const writable = {
      abort: () => {
        queue = queue.then(end);

        return queue;
      },
      close: () =>
        enqueue(() => {
          isOpen = false;

          const commit = () => {
            release();

            const entries = entriesAt(directoryPath);

            entries.set(
              storedName(entries, name),
              isChanged ? new NodeFile([content], name) : stored,
            );

            opfs.commits.push(writable);
          };

          if (!holdCommits) {
            return commit();
          }

          return new Promise((resolve, reject) => {
            opfs.heldCommits.push({
              fail: () => {
                release();
                reject(new Error("OPFS write failed"));
              },
              name: name,
              succeed: () => {
                commit();
                resolve();
              },
              writable: writable,
            });
          });
        }),
      seek: (offset) =>
        enqueue(() => {
          position = offset;
        }),
      truncate: (size) =>
        enqueue(() => {
          resize(size);
          isChanged = true;
          position = Math.min(position, size);
        }),
      write: (data) =>
        enqueue(async () => {
          const bytes = await toBytes(data);

          if (bytes.length === 0) {
            return;
          }

          const newPosition = position + bytes.length;

          if (newPosition > content.length) {
            resize(newPosition);
          }

          content.set(bytes, position);
          isChanged = true;
          position = newPosition;
        }),
    };

    if (keepExistingData) {
      content = new Uint8Array(await stored.arrayBuffer());
    }

    opfs.writables.push(writable);

    return writable;
  };

  const fileHandle = (directoryPath, name) => ({
    createWritable: async ({keepExistingData = false} = {}) =>
      openWritable(directoryPath, name, keepExistingData),
    getFile: async () => snapshotFile(directoryPath, name),
  });

  const directoryHandle = (path) => ({
    getDirectoryHandle: async (name, {create = false} = {}) => {
      const checkedName = checkName(name, allowBackslash);
      const entries = entriesAt(path);
      const entryName = storedName(entries, checkedName);

      if (create && !entries.has(entryName)) {
        entries.set(entryName, new Map());
      }

      const entryPath = [...path, entryName];
      entriesAt(entryPath);

      return directoryHandle(entryPath);
    },
    getFileHandle: async (name, {create = false} = {}) => {
      const checkedName = checkName(name, allowBackslash);
      const entries = entriesAt(path);
      const entryName = storedName(entries, checkedName);

      if (create && !entries.has(entryName)) {
        entries.set(entryName, new NodeFile([], entryName));
      }

      fileAt(path, entryName);

      return fileHandle(path, entryName);
    },
    // The names are the ones from the start of the listing.
    keys: async function* () {
      yield* Array.from(entriesAt(path).keys());
    },
    removeEntry: async (name, {recursive = false} = {}) => {
      const checkedName = checkName(name, allowBackslash);
      const entries = entriesAt(path);
      const entryName = storedName(entries, checkedName);
      const entry = entries.get(entryName);
      const entryPath = [...path, entryName];

      if (entry === undefined) {
        throw notFoundError();
      }

      // The entry is the file of an open writable, or a directory around one.
      if (
        openPaths.some((openPath) =>
          entryPath.every(
            (component, index) =>
              openPath[index] !== undefined &&
              foldName(component) === foldName(openPath[index]),
          ),
        )
      ) {
        throw new DOMException(
          "Entry has an open writable",
          "NoModificationAllowedError",
        );
      }

      if (entry instanceof Map && entry.size > 0 && !recursive) {
        throw new DOMException(
          "Directory is not empty",
          "InvalidModificationError",
        );
      }

      entries.delete(entryName);
    },
  });

  Object.defineProperty(navigator, "storage", {
    configurable: true,
    value: {getDirectory: async () => directoryHandle([])},
  });

  if (!navigator.locks || droppableLocks) {
    const locks = lockManager();

    Object.defineProperty(navigator, "locks", {
      configurable: true,
      value: locks,
    });

    opfs.dropLocks = locks.drop;
  }

  return opfs;
}

// Installs an OPFS where the app's files are the ones of a directory on disk, at the given relative path. A
// call with a path that starts with it finds the same files on the BEAM and on the client, each from
// its own working directory. The directories above it have nothing else in them. The relative path has
// to be a POSIX one.
export function installOpfsWithDirectory(diskPath, relativePath) {
  let entries = readDirectory(diskPath);

  for (const name of relativePath.split("/").reverse()) {
    entries = new Map([[name, entries]]);
  }

  // The BEAM takes a backslash in a name outside Windows.
  const opfs = installOpfs({allowBackslash: true});
  opfs.files.set("hologram_files", entries);

  return opfs;
}

// Gives the name an entry has in Chrome, which refuses some names and takes a lone surrogate as U+FFFD.
function checkName(name, allowBackslash) {
  if (
    ["", ".", ".."].includes(name) ||
    name.includes("/") ||
    (name.includes("\\") && !allowBackslash)
  ) {
    throw new TypeError("Name is not allowed");
  }

  return name.toWellFormed();
}

// Gives the locks of a page. They're given in the order they're asked for.
//
// drop() does what Safari does when it keeps a page for the Back button: the locks are released and the
// promises of their requests rejected, while the callbacks go on. The callback of a request that still
// waits never runs.
function lockManager() {
  let requests = [];

  return {
    drop: () => {
      for (const request of requests) {
        request.isDropped = true;
        request.release();

        request.reject(new DOMException("The page was left", "AbortError"));
      }

      requests = [];
    },
    request: async (name, ...args) => {
      const callback = args.pop();
      const [{mode = "exclusive"} = {}] = args;

      const earlier = requests.filter(
        (request) =>
          request.name === name &&
          (mode === "exclusive" || request.mode === "exclusive"),
      );

      const {promise: released, resolve: release} = Promise.withResolvers();
      const {promise: dropped, reject} = Promise.withResolvers();
      const request = {isDropped: false, mode, name, reject, release, released};

      requests.push(request);

      const run = async () => {
        try {
          await Promise.all(earlier.map(({released}) => released));

          return request.isDropped ? null : await callback({mode, name});
        } finally {
          requests = requests.filter((other) => other !== request);
          release();
        }
      };

      return Promise.race([dropped, run()]);
    },
  };
}

function notFoundError() {
  return new DOMException("Entry not found", "NotFoundError");
}

function readDirectory(path) {
  const entries = readdirSync(path).map((name) => {
    const entryPath = join(path, name);
    const stat = statSync(entryPath);

    const content = stat.isDirectory()
      ? readDirectory(entryPath)
      : new NodeFile([readFileSync(entryPath)], name, {
          lastModified: Math.floor(stat.mtimeMs),
        });

    return [name, content];
  });

  return new Map(entries);
}

// Gives the position in a blob of the given size that an argument of its slice() stands for.
function sliceIndex(index, size) {
  return index < 0 ? Math.max(0, size + index) : Math.min(index, size);
}

// Gives the bytes of what write() was called with, as a copy.
function toBytes(data) {
  if (typeof data === "string") {
    return new TextEncoder().encode(data);
  }

  if (ArrayBuffer.isView(data)) {
    return new Uint8Array(
      data.buffer,
      data.byteOffset,
      data.byteLength,
    ).slice();
  }

  if (data instanceof ArrayBuffer) {
    return new Uint8Array(data.slice());
  }

  return data.arrayBuffer().then((buffer) => new Uint8Array(buffer));
}

function typeMismatchError() {
  return new DOMException("Wrong type of entry", "TypeMismatchError");
}
