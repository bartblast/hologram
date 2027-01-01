"use strict";

import {
  assert,
  defineRuntimeGlobals,
  installOpfs,
  registerWebApis,
  sinon,
  waitForEventLoop,
} from "./support/helpers.mjs";

import Deserializer from "../../assets/js/deserializer.mjs";
import PageSnapshots from "../../assets/js/page_snapshots.mjs";
import Serializer from "../../assets/js/serializer.mjs";

defineRuntimeGlobals();
registerWebApis();

// The snapshots saved stay in memory for the whole file, so each test uses history ids of its own.
describe("PageSnapshots", () => {
  const url = "/page?tab=1";

  let consoleErrorStub;

  const keyOf = (historyId) => PageSnapshots.key(historyId, url);

  const snapshotOf = (instanceId) => ({instanceId: instanceId, url: url});

  const serializedSnapshotOf = (instanceId) =>
    Serializer.serialize(snapshotOf(instanceId), "client");

  // The instance id in the copy session storage holds under the given key, or null with no copy.
  const sessionCopyOf = (snapshotKey) => {
    const serialized = sessionStorage.getItem(snapshotKey);

    return serialized && Deserializer.deserialize(serialized).instanceId;
  };

  // The instance id in the file under the given key.
  const fileOf = async (opfs, snapshotKey) => {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const serializedSnapshot = await opfs.files.get(snapshotKey).text();

    return Deserializer.deserialize(serializedSnapshot).instanceId;
  };

  // Settles the held commits newest first, failing the ones of the given writables, until
  // none is held. A write made only once an earlier one settles is held after it, and settled
  // then.
  const settleCommitsNewestFirst = async (opfs, failing = []) => {
    await waitForEventLoop();

    for (;;) {
      const held = opfs.heldCommits;

      if (held.length === 0) {
        return;
      }

      const newest = held.reduce((latest, commit) =>
        opfs.writables.indexOf(commit.writable) >
        opfs.writables.indexOf(latest.writable)
          ? commit
          : latest,
      );

      opfs.heldCommits.splice(opfs.heldCommits.indexOf(newest), 1);

      if (failing.includes(newest.writable)) {
        newest.fail();
      } else {
        newest.succeed();
      }

      await waitForEventLoop();
    }
  };

  beforeEach(() => {
    consoleErrorStub = sinon.stub(console, "error");
  });

  afterEach(() => {
    delete navigator.storage;

    consoleErrorStub.restore();
    sessionStorage.clear();
  });

  // An entry left through a client-side navigation has its snapshot in OPFS. Left again later by
  // a full page load, it gets a newer one in session storage, and the one in OPFS stays.
  describe("get()", () => {
    it("answers the copy in session storage over an older one in OPFS", async () => {
      const opfs = installOpfs();
      const snapshotKey = keyOf("get-1");

      opfs.files.set(snapshotKey, serializedSnapshotOf("opfs-instance"));

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("session-storage-instance"),
      );

      assert.deepStrictEqual(
        await PageSnapshots.get("get-1", url),
        snapshotOf("session-storage-instance"),
      );
    });

    it("answers the copy in OPFS when session storage holds none", async () => {
      const opfs = installOpfs();

      opfs.files.set(keyOf("get-2"), serializedSnapshotOf("opfs-instance"));

      assert.deepStrictEqual(
        await PageSnapshots.get("get-2", url),
        snapshotOf("opfs-instance"),
      );
    });

    // A browser that denies the page storage access throws on any use of session storage.
    it("answers the copy in OPFS when session storage can't be read", async () => {
      const opfs = installOpfs();

      opfs.files.set(keyOf("get-3"), serializedSnapshotOf("opfs-instance"));

      const getItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "getItem")
        .throws(new DOMException("Access denied", "SecurityError"));

      let pageSnapshot;

      try {
        pageSnapshot = await PageSnapshots.get("get-3", url);
      } finally {
        getItemStub.restore();
      }

      assert.deepStrictEqual(pageSnapshot, snapshotOf("opfs-instance"));
    });

    it("answers null when the copy in session storage can't be read back, over an older one in OPFS", async () => {
      const opfs = installOpfs();
      const snapshotKey = keyOf("get-4");

      opfs.files.set(snapshotKey, serializedSnapshotOf("opfs-instance"));
      sessionStorage.setItem(snapshotKey, "not a serialized snapshot");

      assert.isNull(await PageSnapshots.get("get-4", url));
    });
  });

  describe("holding()", () => {
    it("finds every snapshot in memory that holds the list itself", () => {
      const list = [];
      const snapshot1 = {...snapshotOf("holding-1"), pendingActions: list};
      const snapshot2 = {...snapshotOf("holding-2"), pendingActions: list};
      const otherSnapshot = {...snapshotOf("holding-3"), pendingActions: []};

      PageSnapshots.put("holding-1", url, snapshot1, true);
      PageSnapshots.put("holding-1", "/other", snapshot2, true);
      PageSnapshots.put("holding-2", url, otherSnapshot, true);

      assert.deepStrictEqual(PageSnapshots.holding(list), [
        snapshot1,
        snapshot2,
      ]);
    });

    it("finds none when no snapshot holds the list", () => {
      assert.deepStrictEqual(PageSnapshots.holding([]), []);
    });
  });

  describe("key()", () => {
    it("is the same for the same entry and URL", () => {
      assert.equal(
        PageSnapshots.key("entry-1", "/page?tab=1"),
        PageSnapshots.key("entry-1", "/page?tab=1"),
      );
    });

    it("differs between entries", () => {
      assert.notEqual(
        PageSnapshots.key("entry-1", "/page?tab=1"),
        PageSnapshots.key("entry-2", "/page?tab=1"),
      );
    });

    it("differs between URLs", () => {
      assert.notEqual(
        PageSnapshots.key("entry-1", "/page?tab=1"),
        PageSnapshots.key("entry-1", "/page?tab=2"),
      );
    });

    // Names an OPFS file.
    it("is short and holds no character of the URL's own, whatever the URL", () => {
      assert.match(
        PageSnapshots.key("entry-1", `/page?query=${"a/".repeat(5_000)}`),
        /^hologram_page_snapshot_entry-1_[0-9a-z]{1,11}$/,
      );
    });
  });

  describe("moveSessionCopies()", () => {
    it("moves the copies to OPFS and leaves the other items of session storage", async () => {
      const opfs = installOpfs();
      const snapshotKey1 = keyOf("move-1");
      const snapshotKey2 = keyOf("move-2");

      sessionStorage.setItem(snapshotKey1, serializedSnapshotOf("instance-1"));
      sessionStorage.setItem(snapshotKey2, serializedSnapshotOf("instance-2"));
      sessionStorage.setItem("app_item", "kept");

      await PageSnapshots.moveSessionCopies();

      assert.equal(await fileOf(opfs, snapshotKey1), "instance-1");
      assert.equal(await fileOf(opfs, snapshotKey2), "instance-2");
      assert.deepStrictEqual(Object.keys(sessionStorage), ["app_item"]);
    });

    it("writes the copies one after the other", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey1 = keyOf("move-3");
      const snapshotKey2 = keyOf("move-4");

      sessionStorage.setItem(snapshotKey1, serializedSnapshotOf("instance-3"));
      sessionStorage.setItem(snapshotKey2, serializedSnapshotOf("instance-4"));

      const moving = PageSnapshots.moveSessionCopies();
      await waitForEventLoop();

      assert.lengthOf(opfs.writables, 1);
      assert.equal(sessionCopyOf(snapshotKey1), "instance-3");

      await settleCommitsNewestFirst(opfs);
      await moving;

      assert.lengthOf(opfs.writables, 2);
    });

    // A key written before snapshots were kept by URL too, which nothing looks up any more.
    it("only removes a copy under a key with no URL", async () => {
      const opfs = installOpfs();
      const oldKey = "hologram_page_snapshot_move-5";
      const otherKey1 = keyOf("move-6");
      const otherKey2 = keyOf("move-7");

      sessionStorage.setItem(otherKey1, serializedSnapshotOf("instance-6"));
      sessionStorage.setItem(oldKey, serializedSnapshotOf("instance-5"));
      sessionStorage.setItem(otherKey2, serializedSnapshotOf("instance-7"));

      await PageSnapshots.moveSessionCopies();

      assert.isNull(sessionStorage.getItem(oldKey));
      assert.sameMembers(Array.from(opfs.files.keys()), [otherKey1, otherKey2]);
    });

    it("leaves a copy whose key can't name a file", async () => {
      const opfs = installOpfs();
      const snapshotKey = keyOf("app/state");
      const otherKey1 = keyOf("move-8");
      const otherKey2 = keyOf("move-9");

      sessionStorage.setItem(otherKey1, serializedSnapshotOf("instance-8"));
      sessionStorage.setItem(snapshotKey, serializedSnapshotOf("app-instance"));
      sessionStorage.setItem(otherKey2, serializedSnapshotOf("instance-9"));

      await PageSnapshots.moveSessionCopies();

      assert.sameMembers(Array.from(opfs.files.keys()), [otherKey1, otherKey2]);
      assert.equal(sessionCopyOf(snapshotKey), "app-instance");
    });

    it("doesn't move a copy that a save in flight replaces", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey = keyOf("move-10");

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("older-instance"),
      );

      const saving = PageSnapshots.put(
        "move-10",
        url,
        snapshotOf("saved-instance"),
      );

      const moving = PageSnapshots.moveSessionCopies();

      await settleCommitsNewestFirst(opfs);
      await Promise.all([saving, moving]);

      assert.equal(await fileOf(opfs, snapshotKey), "saved-instance");
      assert.lengthOf(opfs.writables, 1);
      assert.isNull(sessionStorage.getItem(snapshotKey));
    });

    it("leaves the copy a save on beforeunload writes meanwhile", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey = keyOf("move-11");

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("older-instance"),
      );

      const moving = PageSnapshots.moveSessionCopies();
      await waitForEventLoop();

      assert.lengthOf(opfs.heldCommits, 1);

      PageSnapshots.put("move-11", url, snapshotOf("unload-instance"), true);

      await settleCommitsNewestFirst(opfs);
      await moving;

      assert.equal(sessionCopyOf(snapshotKey), "unload-instance");
    });

    // While this document was in the back/forward cache, say.
    it("leaves the copy another document writes meanwhile", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey = keyOf("move-12");

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("older-instance"),
      );

      const moving = PageSnapshots.moveSessionCopies();
      await waitForEventLoop();

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("newer-instance"),
      );

      await settleCommitsNewestFirst(opfs);
      await moving;

      assert.equal(sessionCopyOf(snapshotKey), "newer-instance");
    });

    // The save that waits behind the move is older than the one on beforeunload, and writes its
    // state over the moved one.
    it("leaves a copy a save on beforeunload wrote while the move waited", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey = keyOf("move-13");

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("older-instance"),
      );

      const firstSaving = PageSnapshots.put(
        "move-13",
        url,
        snapshotOf("first-save"),
      );

      const moving = PageSnapshots.moveSessionCopies();

      const secondSaving = PageSnapshots.put(
        "move-13",
        url,
        snapshotOf("second-save"),
      );

      PageSnapshots.put("move-13", url, snapshotOf("unload-instance"), true);

      await settleCommitsNewestFirst(opfs);
      await Promise.all([firstSaving, moving, secondSaving]);

      assert.equal(await fileOf(opfs, snapshotKey), "second-save");
      assert.equal(sessionCopyOf(snapshotKey), "unload-instance");
    });

    it("stops at a write that fails, whose copy stays too", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey1 = keyOf("move-14");
      const snapshotKey2 = keyOf("move-15");

      sessionStorage.setItem(snapshotKey1, serializedSnapshotOf("instance-14"));
      sessionStorage.setItem(snapshotKey2, serializedSnapshotOf("instance-15"));

      const moving = PageSnapshots.moveSessionCopies();
      await waitForEventLoop();

      await settleCommitsNewestFirst(opfs, [opfs.writables[0]]);
      await moving;

      assert.lengthOf(opfs.writables, 1);
      sinon.assert.notCalled(consoleErrorStub);
      assert.equal(sessionCopyOf(snapshotKey1), "instance-14");
      assert.equal(sessionCopyOf(snapshotKey2), "instance-15");
    });

    it("moves nothing when the browser denies storage", async () => {
      const opfs = installOpfs();

      const originalDescriptor = Object.getOwnPropertyDescriptor(
        globalThis,
        "sessionStorage",
      );

      Object.defineProperty(globalThis, "sessionStorage", {
        configurable: true,
        get: () => {
          throw new DOMException("Access denied", "SecurityError");
        },
      });

      try {
        await PageSnapshots.moveSessionCopies();
      } finally {
        Object.defineProperty(globalThis, "sessionStorage", originalDescriptor);
      }

      assert.lengthOf(opfs.writables, 0);
    });

    // A rejected write would fail every later save under its key.
    it("doesn't fail when a copy can't be read", async () => {
      const opfs = installOpfs();

      sessionStorage.setItem(
        keyOf("move-16"),
        serializedSnapshotOf("instance-16"),
      );

      const getItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "getItem")
        .throws(new DOMException("Access denied", "SecurityError"));

      try {
        await PageSnapshots.moveSessionCopies();
      } finally {
        getItemStub.restore();
      }

      assert.lengthOf(opfs.writables, 0);
    });
  });

  describe("put()", () => {
    // The browser doesn't wait for async work when the page is closing.
    it("has written to session storage by the time it returns, with forceSync", () => {
      const opfs = installOpfs();

      PageSnapshots.put("put-1", url, snapshotOf("unload-instance"), true);

      assert.equal(sessionCopyOf(keyOf("put-1")), "unload-instance");
      assert.lengthOf(opfs.writables, 0);
    });

    // jsdom has no OPFS.
    it("writes to session storage when OPFS can't be written", async () => {
      await PageSnapshots.put("put-2", url, snapshotOf("saved-instance"));

      assert.equal(sessionCopyOf(keyOf("put-2")), "saved-instance");
    });

    // The document can live on past beforeunload, when the unload is cancelled or the link was
    // a download.
    it("keeps the copy a save on beforeunload put in session storage when an earlier write to OPFS commits after it", async () => {
      const opfs = installOpfs({holdCommits: true});

      const saving = PageSnapshots.put(
        "put-3",
        url,
        snapshotOf("earlier-instance"),
      );

      await waitForEventLoop();

      PageSnapshots.put("put-3", url, snapshotOf("unload-instance"), true);

      await settleCommitsNewestFirst(opfs);
      await saving;

      assert.equal(sessionCopyOf(keyOf("put-3")), "unload-instance");
    });

    it("keeps the copy a save on beforeunload put in session storage when an earlier write to OPFS fails after it", async () => {
      const opfs = installOpfs({holdCommits: true});

      const saving = PageSnapshots.put(
        "put-4",
        url,
        snapshotOf("earlier-instance"),
      );

      await waitForEventLoop();

      PageSnapshots.put("put-4", url, snapshotOf("unload-instance"), true);

      await settleCommitsNewestFirst(opfs, [opfs.writables[0]]);
      await saving;

      assert.equal(sessionCopyOf(keyOf("put-4")), "unload-instance");
    });

    // The copy left in session storage is the older one then.
    it("removes the copy in session storage when a save on beforeunload couldn't write it", async () => {
      const opfs = installOpfs({holdCommits: true});
      const snapshotKey = keyOf("put-5");

      sessionStorage.setItem(
        snapshotKey,
        serializedSnapshotOf("older-instance"),
      );

      const saving = PageSnapshots.put(
        "put-5",
        url,
        snapshotOf("saved-instance"),
      );

      await waitForEventLoop();

      const setItemStub = sinon
        .stub(Object.getPrototypeOf(sessionStorage), "setItem")
        .throws(new DOMException("Quota exceeded", "QuotaExceededError"));

      try {
        PageSnapshots.put("put-5", url, snapshotOf("unload-instance"), true);
      } finally {
        setItemStub.restore();
      }

      await settleCommitsNewestFirst(opfs);
      await saving;

      assert.isNull(sessionStorage.getItem(snapshotKey));
    });

    it("leaves no copy in session storage when the earlier of two overlapping writes to OPFS fails", async () => {
      const opfs = installOpfs({holdCommits: true});

      const firstSaving = PageSnapshots.put(
        "put-6",
        url,
        snapshotOf("first-save"),
      );

      const secondSaving = PageSnapshots.put(
        "put-6",
        url,
        snapshotOf("second-save"),
      );

      await waitForEventLoop();

      await settleCommitsNewestFirst(opfs, [opfs.writables[0]]);
      await Promise.all([firstSaving, secondSaving]);

      assert.isNull(sessionStorage.getItem(keyOf("put-6")));
    });

    it("commits the writes to OPFS under one key in the order the saves were made", async () => {
      const opfs = installOpfs({holdCommits: true});

      const firstSaving = PageSnapshots.put(
        "put-7",
        url,
        snapshotOf("first-save"),
      );

      const secondSaving = PageSnapshots.put(
        "put-7",
        url,
        snapshotOf("second-save"),
      );

      await settleCommitsNewestFirst(opfs);
      await Promise.all([firstSaving, secondSaving]);

      assert.lengthOf(opfs.commits, 2);
      assert.deepStrictEqual(opfs.commits, opfs.writables);
      assert.equal(await fileOf(opfs, keyOf("put-7")), "second-save");
    });
  });

  describe("putAgain()", () => {
    it("stores the snapshot as it is now under its own key", async () => {
      const opfs = installOpfs();
      const snapshot = snapshotOf("first-save");

      await PageSnapshots.put("again-1", url, snapshot);
      await PageSnapshots.put("again-2", url, snapshotOf("other-save"));

      snapshot.instanceId = "changed";
      await PageSnapshots.putAgain(snapshot);

      assert.equal(await fileOf(opfs, keyOf("again-1")), "changed");
      assert.equal(await fileOf(opfs, keyOf("again-2")), "other-save");
    });

    it("stores the snapshot in session storage before it returns when told to", async () => {
      installOpfs();
      const snapshot = snapshotOf("first-save");
      await PageSnapshots.put("again-3", url, snapshot);

      snapshot.instanceId = "changed";
      PageSnapshots.putAgain(snapshot, true);

      assert.equal(sessionCopyOf(keyOf("again-3")), "changed");
    });
  });
});
