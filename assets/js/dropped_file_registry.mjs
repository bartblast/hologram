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

  static put(id, value) {
    $.entries.set(id, value);
  }
}

const $ = DroppedFileRegistry;
