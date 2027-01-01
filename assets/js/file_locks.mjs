"use strict";

// The locks that keep the changes of the client's files apart, in all the tabs of the origin. They're Web
// Locks, one for each path, so changes of different files run at the same time.
//
// A path is a list of names, from the app's folder down, like ["dir", "a.txt"], and has at least one. The
// app's folder itself has no lock, as it can't be deleted or renamed.
export default class FileLocks {
  // What the name of each lock starts with.
  static #PREFIX = "hologram_files";

  // Runs an operation with the locks of the paths, and gives its result:
  //
  //   - exclusive: what the operation changes, like a file that it writes or deletes
  //   - shared: what must stay as it is, like a file that it reads
  //   - create: a folder that it makes, and leaves alone when it's there
  //
  // The folders above each path are shared too, so an exclusive folder keeps out whatever runs inside it.
  //
  // The locks are taken one after another, in the order of their names, which is the same in all the tabs. So
  // whoever waits for a lock has only ones that come before it, and no two operations can wait for each
  // other. An operation must not ask for locks itself, as it could wait for its own.
  static async run({create = [], exclusive = [], shared = []}, operation) {
    const locks = $.#locks({create, exclusive, shared});

    const next = (index) => {
      if (index === locks.length) {
        return operation();
      }

      const [name, mode] = locks[index];

      return navigator.locks.request(name, {mode}, () => next(index + 1));
    };

    return next(0);
  }

  // Gives the same name for all the names that can lead to one file. Safari ignores case and how a letter is
  // composed, as macOS does. It's done in every browser, as the only harm is that a few changes wait for
  // no reason.
  //
  // Without the lowercase "ẞ" differs from "ß", and without the NFD before the uppercase the order of the
  // combining marks can matter. No known letter needs the NFD after it, which only makes sure that the
  // result is decomposed. A lone surrogate is replaced, as a browser could refuse it in the name of a lock.
  static #foldName(name) {
    return name
      .toLowerCase()
      .normalize("NFD")
      .toUpperCase()
      .normalize("NFD")
      .toWellFormed();
  }

  // Gives the names and the modes of the locks, each name once, in the order they're taken. A folder comes
  // before what's in it.
  static #locks({create, exclusive, shared}) {
    const modes = new Map();

    const add = (name, mode) => {
      if (mode === "exclusive" || !modes.has(name)) {
        modes.set(name, mode);
      }
    };

    // Gives the name of the path's own lock.
    const addPath = (path, mode) =>
      path.reduce((parent, name, index) => {
        const lockName = `${parent}/${$.#foldName(name)}`;
        add(lockName, index === path.length - 1 ? mode : "shared");

        return lockName;
      }, $.#PREFIX);

    for (const path of exclusive) {
      addPath(path, "exclusive");
    }

    for (const path of shared) {
      addPath(path, "shared");
    }

    // Nothing can be in a folder that isn't there yet, so making one has to keep out only those that make,
    // change or delete the same path. With an exclusive lock on the folder, File.mkdir_p/1, which makes
    // each folder of its path, would wait for every change inside them. No path has a lock with a "/" at the
    // end of its name.
    for (const path of create) {
      add(`${addPath(path, "shared")}/`, "exclusive");
    }

    return Array.from(modes).sort(([left], [right]) => (left < right ? -1 : 1));
  }
}

const $ = FileLocks;
