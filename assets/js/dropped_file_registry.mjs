"use strict";

// The files and folders dropped on the page, by the id in the path their %Hologram.File{} carries,
// /$hologram/drops/<id>/<name>: a FileSystemFileEntry or a FileSystemDirectoryEntry, or a File for a
// file without an entry. All stay usable after the drop event, so the path keeps naming them (see
// file_system.mjs). They are never freed, so a dropped file lives as long as the page, and a path
// kept in state doesn't survive a reload.
//
// TODO: free the entries a page no longer needs, along with the other client registries (#1211).
export default class DroppedFileRegistry {
  // Made public to make tests easier
  static entries = new Map();

  // Gives the last part of the path of what was dropped: its name, as the browser gives it. Only a File
  // built by a script can have a name that can't be a part of a path.
  static pathName(value) {
    const name = value.name.replace(/[/\0]/g, ":");

    return ["", ".", ".."].includes(name) ? "file" : name;
  }

  static put(id, value) {
    $.entries.set(id, value);
  }
}

const $ = DroppedFileRegistry;
