"use strict";

// The browser's private file system (OPFS), held in memory. The compiled code runner loads this file, so
// it must not import jsdom, chai, sinon or helpers.mjs, which are slow to load.

import {File as NodeFile} from "node:buffer";
import {readdirSync, readFileSync, statSync} from "node:fs";
import {join} from "node:path";

// Neither jsdom nor node has OPFS. The root directory held in memory: a read finds the files the test put in it,
// and a write commits when it closes, or, with commits held, when the test settles it. A file is a
// string, a byte array or a File, by its name, and a directory is a Map of its own entries.
export function installOpfs({holdCommits = false} = {}) {
  const opfs = {
    commits: [],
    files: new Map(),
    heldCommits: [],
    writables: [],
  };

  const directoryHandle = (entries) => ({
    getDirectoryHandle: async (name) => {
      if (!entries.has(name)) {
        throw new DOMException("Directory not found", "NotFoundError");
      }

      if (!(entries.get(name) instanceof Map)) {
        throw new DOMException("Not a directory", "TypeMismatchError");
      }

      return directoryHandle(entries.get(name));
    },
    getFileHandle: async (name, {create = false} = {}) => {
      if (!create && !entries.has(name)) {
        throw new DOMException("File not found", "NotFoundError");
      }

      if (entries.get(name) instanceof Map) {
        throw new DOMException("Not a file", "TypeMismatchError");
      }

      return {
        createWritable: async () => {
          let content;

          const writable = {
            close: () => {
              const commit = () => {
                entries.set(name, content);
                opfs.commits.push(writable);
              };

              if (!holdCommits) {
                commit();
                return Promise.resolve();
              }

              return new Promise((resolve, reject) => {
                opfs.heldCommits.push({
                  fail: () => reject(new Error("OPFS write failed")),
                  name: name,
                  succeed: () => {
                    commit();
                    resolve();
                  },
                  writable: writable,
                });
              });
            },
            write: async (data) => {
              content = data;
            },
          };

          opfs.writables.push(writable);

          return writable;
        },
        getFile: async () => {
          const file = entries.get(name);

          return file instanceof NodeFile ? file : new NodeFile([file], name);
        },
      };
    },
    keys: async function* () {
      yield* entries.keys();
    },
  });

  Object.defineProperty(navigator, "storage", {
    configurable: true,
    value: {getDirectory: async () => directoryHandle(opfs.files)},
  });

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

  const opfs = installOpfs();
  opfs.files.set("hologram_files", entries);

  return opfs;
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
