"use strict";

import {assert, defineRuntimeGlobals} from "./support/helpers.mjs";

import Batch from "../../assets/js/batch.mjs";
import Config from "../../assets/js/config.mjs";

defineRuntimeGlobals();

describe("Batch", () => {
  const NOTE = "MyApp.Note";
  const TAG = "MyApp.Tag";

  const create = (id) => ({entity_id: id, entity_type: NOTE, op: "create"});

  describe("append()", () => {
    it("keeps the writes in the order they were made", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));

      assert.deepStrictEqual(
        batch.writes.map((write) => write.entity_id),
        ["n1", "n2"],
      );
    });

    describe("the size limit", () => {
      const maxBatchSize = Config.maxBatchSize;

      const sizeOf = (writes) => Buffer.byteLength(JSON.stringify(writes));

      afterEach(() => {
        Config.maxBatchSize = maxBatchSize;
      });

      describe("set by the app", () => {
        afterEach(() => {
          delete globalThis.Hologram.config.maxBatchSize;
        });

        it("holds the batch to it when it is below the server's", () => {
          const batch = new Batch("notes");
          const writes = [create("n1"), create("n2")];
          globalThis.Hologram.config.maxBatchSize = sizeOf(writes) - 1;

          assert.isNull(batch.append(writes[0]));
          assert.equal(batch.append(writes[1]), sizeOf(writes));

          globalThis.Hologram.config.maxBatchSize = sizeOf(writes);

          assert.isNull(batch.append(writes[1]));
          assert.deepStrictEqual(batch.writes, writes);
        });
      });

      it("adds writes that take it exactly to the limit", () => {
        const batch = new Batch("notes");
        const writes = [create("n1"), create("n2")];
        Config.maxBatchSize = sizeOf(writes);

        assert.isNull(batch.append(writes[0]));
        assert.isNull(batch.append(writes[1]));

        assert.deepStrictEqual(batch.writes, writes);
      });

      it("answers the size of writes that take it one byte over, and adds nothing", () => {
        const batch = new Batch("notes");
        const writes = [create("n1"), create("n2")];
        Config.maxBatchSize = sizeOf(writes) - 1;

        assert.isNull(batch.append(writes[0]));
        assert.equal(batch.append(writes[1]), sizeOf(writes));

        assert.deepStrictEqual(batch.writes, [writes[0]]);
      });

      it("adds all the writes of one call or none", () => {
        const batch = new Batch("notes");
        const writes = [create("n1"), create("n2")];
        Config.maxBatchSize = sizeOf(writes) - 1;

        assert.equal(batch.append(writes), sizeOf(writes));
        assert.deepStrictEqual(batch.writes, []);

        assert.isNull(batch.append(writes[0]));
        assert.deepStrictEqual(batch.writes, [writes[0]]);
      });

      // More than the engine can spread into one call.
      it("adds and refuses a call of any number of writes", () => {
        const batch = new Batch("notes");
        const writes = Array.from({length: 150_000}, () => create("n1"));
        Config.maxBatchSize = sizeOf(writes) - 1;

        assert.equal(batch.append(writes), sizeOf(writes));
        assert.equal(batch.writes.length, 0);

        Config.maxBatchSize = sizeOf(writes);

        assert.isNull(batch.append(writes));
        assert.equal(batch.writes.length, 150_000);
      });

      it("counts the bytes of a text, not its characters", () => {
        const batch = new Batch("notes");
        const write = {...create("n1"), new_data: {title: "zażółć 😀"}};
        Config.maxBatchSize = sizeOf([write]) - 1;

        assert.equal(batch.append(write), sizeOf([write]));

        Config.maxBatchSize = sizeOf([write]);

        assert.isNull(batch.append(write));
      });

      it("counts a lone surrogate as the replacement character sent for it", () => {
        const batch = new Batch("notes");
        const write = {...create("n1"), new_data: {title: "a\ud800"}};

        Config.maxBatchSize = sizeOf([
          {...create("n1"), new_data: {title: "a\ufffd"}},
        ]);

        assert.isNull(batch.append(write));
      });

      it("counts a BigInt as the string sent for it", () => {
        const batch = new Batch("notes");
        const write = {
          ...create("n1"),
          attribute_ops: {stock: {increment: 9007199254740993n}},
        };

        const size = sizeOf([
          {
            ...create("n1"),
            attribute_ops: {stock: {increment: "9007199254740993"}},
          },
        ]);

        Config.maxBatchSize = size - 1;

        assert.equal(batch.append(write), size);
      });

      it("gives back the room of writes cut off the end", () => {
        const batch = new Batch("notes");
        const writes = [create("n1"), create("n2")];
        Config.maxBatchSize = sizeOf(writes);

        batch.append(writes);
        assert.isNotNull(batch.append(create("n3")));

        batch.writes.length = 1;

        assert.isNull(batch.append(create("n3")));
        assert.isNotNull(batch.append(create("n4")));

        assert.deepStrictEqual(batch.writes, [writes[0], create("n3")]);
      });
    });
  });

  describe("constructor()", () => {
    it("gives each batch an id of its own", () => {
      const batch = new Batch("notes");

      assert.match(batch.id, /^[0-9A-Za-z]{22}$/);
      assert.notEqual(batch.id, new Batch("notes").id);
    });
  });

  describe("fromRecord()", () => {
    const record = {
      actorKey: "u1",
      answeredThrough: 3,
      copy: "cursor-1",
      id: "4fXPgrMlrHtYA9xPEmAuCe",
      seq: 4,
      syncedWriteIndexes: [1],
      writes: [create("n1"), create("n2")],
    };

    it("builds a pending batch out of what was kept", async () => {
      const batch = Batch.fromRecord(record);

      assert.equal(batch.actorKey, "u1");
      assert.equal(batch.answeredThrough, 3);
      assert.equal(batch.copy, "cursor-1");
      assert.equal(batch.id, "4fXPgrMlrHtYA9xPEmAuCe");
      assert.equal(batch.seq, 4);
      assert.equal(batch.state, "pending");
      assert.deepStrictEqual(batch.writes, [create("n1"), create("n2")]);

      assert.isFalse(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));

      // Already written down, so the sender has nothing to wait for before shipping it.
      assert.isUndefined(await batch.recorded);
    });

    // A record an older bundle kept.
    it("reads a record with no copy as one made against none", () => {
      const {copy: _copy, ...older} = record;

      assert.isNull(Batch.fromRecord(older).copy);
    });

    // A record an older bundle kept.
    it("reads a record with no answered-through number as one that doesn't say", () => {
      const {answeredThrough: _answeredThrough, ...older} = record;

      assert.isNull(Batch.fromRecord(older).answeredThrough);
    });

    // The page that opened it is gone, and so is the component its cid named.
    it("names no target", () => {
      assert.isNull(Batch.fromRecord(record).target);
    });

    it("round-trips through record()", () => {
      assert.deepStrictEqual(Batch.fromRecord(record).record(), record);
    });
  });

  describe("include() and forgetIncluded()", () => {
    const edge = {
      entity_id: "n1",
      entity_type: NOTE,
      op: "add_relationship",
      relationship: "tags",
      target_id: "g1",
    };

    it("counts the writes naming the given rows as landed", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));
      batch.append({entity_id: "n1", entity_type: TAG, op: "update"});

      batch.include(new Set([`${NOTE} n1`]));

      assert.isTrue(batch.isLanded(0));
      assert.isFalse(batch.isLanded(1));
      assert.isFalse(batch.isLanded(2));
    });

    it("passes over an edge, which the page's row may not state", () => {
      const batch = new Batch("notes");

      batch.append(edge);
      batch.include(new Set([`${NOTE} n1`]));

      assert.isFalse(batch.isLanded(0));
    });

    it("forgets the given row's writes alone", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));
      batch.include(new Set([`${NOTE} n1`, `${NOTE} n2`]));

      batch.forgetIncluded(NOTE, "n1");
      batch.forgetIncluded(TAG, "n2");

      assert.isFalse(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));
    });

    it("forgets the given row's moves of the given fields alone", () => {
      const batch = new Batch("notes");

      const move = (id, counter) => ({
        attribute_ops: {[counter]: {increment: 1}},
        entity_id: id,
        entity_type: NOTE,
        op: "update",
      });

      batch.append(create("n1"));
      batch.append(move("n1", "likes"));
      batch.append(move("n1", "views"));
      batch.append(move("n2", "likes"));
      batch.include(new Set([`${NOTE} n1`, `${NOTE} n2`]));

      batch.forgetIncludedMoves(NOTE, "n1", ["id", "likes", "title"]);
      batch.forgetIncludedMoves(TAG, "n2", ["likes"]);

      assert.deepStrictEqual(
        batch.writes.map((_write, index) => batch.isLanded(index)),
        [true, false, true, true],
      );
    });

    it("forgets a cancel of the given job when the status is among the fields", () => {
      const batch = new Batch("jobs");

      const cancel = (id) => ({
        entity_id: id,
        entity_type: "MyApp.Job",
        op: "cancel",
      });

      batch.append(cancel("j1"));
      batch.append(cancel("j2"));
      batch.include(new Set(["MyApp.Job j1", "MyApp.Job j2"]));

      batch.forgetIncludedMoves("MyApp.Job", "j1", ["id", "label"]);
      assert.isTrue(batch.isLanded(0));

      batch.forgetIncludedMoves("MyApp.Job", "j1", ["id", "status"]);
      assert.isFalse(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));
    });

    it("keeps the mark of an update setting a status", () => {
      const batch = new Batch("notes");

      batch.append({
        entity_id: "n1",
        entity_type: NOTE,
        new_data: {status: "a"},
        op: "update",
        stamp: 5,
      });

      batch.include(new Set([`${NOTE} n1`]));
      batch.forgetIncludedMoves(NOTE, "n1", ["status"]);

      assert.isTrue(batch.isLanded(0));
    });

    it("keeps what a frame landed when the page's copy goes", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.include(new Set([`${NOTE} n1`]));
      batch.land(new Set([`${NOTE} n1`]));

      batch.forgetIncluded(NOTE, "n1");

      assert.isTrue(batch.isLanded(0));
    });

    it("isn't kept with the batch", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.seal(4);
      batch.include(new Set([`${NOTE} n1`]));

      assert.deepStrictEqual(batch.record().syncedWriteIndexes, []);
    });
  });

  describe("unlanded()", () => {
    const update = {
      attribute_ops: {likes: {increment: 1}},
      entity_id: "n1",
      entity_type: NOTE,
      new_data: {title: "a"},
      op: "update",
      stamp: 5,
    };

    const holding = (write) => {
      const batch = new Batch("notes");
      batch.append(write);

      return batch;
    };

    it("is the write itself while nothing marks it", () => {
      assert.strictEqual(holding(update).unlanded(0), update);
    });

    it("is the values alone of an update the page's copy includes", () => {
      const batch = holding(update);
      batch.include(new Set([`${NOTE} n1`]));

      assert.deepStrictEqual(batch.unlanded(0), {...update, attribute_ops: {}});
      assert.strictEqual(batch.writes[0], update);
      assert.deepStrictEqual(update.attribute_ops, {likes: {increment: 1}});
    });

    it("is nothing of an update that sets no value, once the page's copy includes it", () => {
      const {new_data: _newData, ...move} = update;
      const batch = holding(move);
      batch.include(new Set([`${NOTE} n1`]));

      assert.isNull(batch.unlanded(0));
    });

    it("is nothing of a create the page's copy includes", () => {
      const batch = holding(create("n1"));
      batch.include(new Set([`${NOTE} n1`]));

      assert.isNull(batch.unlanded(0));
    });

    it("is nothing of a write a frame landed, on the page's copy too", () => {
      const batch = holding(update);
      batch.include(new Set([`${NOTE} n1`]));
      batch.land(new Set([`${NOTE} n1`]));

      assert.isNull(batch.unlanded(0));
    });
  });

  describe("isLanded() and land()", () => {
    it("marks the writes naming the given rows", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));

      batch.land(new Set([`${NOTE} n1`]));

      assert.isTrue(batch.isLanded(0));
      assert.isFalse(batch.isLanded(1));
    });

    // Two writes to one row land together, because what came back is the row as the server left
    // it - both of them are in it.
    it("marks every write naming one row", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append({entity_id: "n1", entity_type: NOTE, op: "update"});

      batch.land(new Set([`${NOTE} n1`]));

      assert.isTrue(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));
    });

    it("marks nothing for rows it does not name", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));

      batch.land(new Set([`${NOTE} n9`]));

      assert.isFalse(batch.isLanded(0));
    });

    // One id under two types is two rows, and a frame about one says nothing about the other.
    it("tells apart one id held by two types", () => {
      const batch = new Batch("notes");

      batch.append(create("x1"));
      batch.append({entity_id: "x1", entity_type: TAG, op: "update"});

      batch.land(new Set([`${TAG} x1`]));

      assert.isFalse(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));
    });

    // A batch reaching two windows comes back as two frames, so what the first marked has to
    // survive the second.
    it("keeps what an earlier frame marked", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));

      batch.land(new Set([`${NOTE} n1`]));
      batch.land(new Set([`${NOTE} n2`]));

      assert.isTrue(batch.isLanded(0));
      assert.isTrue(batch.isLanded(1));
    });

    it("marks nothing before a frame names anything", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));

      assert.isFalse(batch.isLanded(0));
    });

    it("answers whether it marked anything that was not marked already", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));

      assert.isTrue(batch.land(new Set([`${NOTE} n1`])));
      assert.isFalse(batch.land(new Set([`${NOTE} n1`])));
      assert.isFalse(batch.land(new Set([`${NOTE} n9`])));
    });
  });

  describe("mark()", () => {
    it("moves the batch to the given state", () => {
      const batch = new Batch("notes");

      batch.mark("sending");

      assert.equal(batch.state, "sending");
    });
  });

  describe("movesCounter()", () => {
    it("is true when any write moves a counter", () => {
      const batch = new Batch(null);

      batch.append([
        {new_data: {title: "first"}, op: "create"},
        {attribute_ops: {likes: {increment: 1}}, op: "update"},
      ]);

      assert.isTrue(batch.movesCounter());
    });

    it("is false when none does", () => {
      const batch = new Batch(null);

      batch.append([
        {new_data: {title: "first"}, op: "create"},
        {attribute_ops: {}, op: "update"},
      ]);

      assert.isFalse(batch.movesCounter());
    });
  });

  describe("record()", () => {
    it("spells the kept fields and nothing else", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.seal(4);

      assert.deepStrictEqual(Object.keys(batch.record()), [
        "actorKey",
        "answeredThrough",
        "copy",
        "id",
        "seq",
        "syncedWriteIndexes",
        "writes",
      ]);
    });

    it("keeps the copy", () => {
      const batch = new Batch("notes");

      batch.copy = "cursor-1";
      batch.seal(4);

      assert.equal(batch.record().copy, "cursor-1");
    });

    it("keeps the answered-through number", () => {
      const batch = new Batch("notes");

      batch.answeredThrough = 3;
      batch.seal(4);

      assert.equal(batch.record().answeredThrough, 3);
    });

    it("keeps the id", () => {
      const batch = new Batch("notes");

      batch.id = "4fXPgrMlrHtYA9xPEmAuCe";
      batch.seal(4);

      assert.equal(batch.record().id, "4fXPgrMlrHtYA9xPEmAuCe");
    });

    it("lists the synced write indexes in order", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append(create("n2"));
      batch.append(create("n3"));
      batch.seal(4);

      batch.land(new Set([`${NOTE} n3`]));
      batch.land(new Set([`${NOTE} n1`]));

      assert.deepStrictEqual(batch.record().syncedWriteIndexes, [0, 2]);
    });
  });

  describe("rowKeys()", () => {
    it("names an edge's source row rather than its target", () => {
      const batch = new Batch("notes");

      batch.append({
        entity_id: "t1",
        entity_type: TAG,
        op: "add_relationship",
        relationship: "notes",
        stamp: 1_756_100_000_123_000,
        target_id: "n1",
      });

      assert.deepStrictEqual(batch.rowKeys(), new Set([`${TAG} t1`]));
    });

    it("names the row of every write, whatever its op", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append({entity_id: "n2", entity_type: NOTE, op: "update"});
      batch.append({entity_id: "n3", entity_type: NOTE, op: "delete"});

      assert.deepStrictEqual(
        batch.rowKeys(),
        new Set([`${NOTE} n1`, `${NOTE} n2`, `${NOTE} n3`]),
      );
    });

    it("names a row once however many writes touch it", () => {
      const batch = new Batch("notes");

      batch.append(create("n1"));
      batch.append({entity_id: "n1", entity_type: NOTE, op: "update"});

      assert.deepStrictEqual(batch.rowKeys(), new Set([`${NOTE} n1`]));
    });

    it("tells apart one id held by two types", () => {
      const batch = new Batch("notes");

      batch.append(create("x1"));
      batch.append({entity_id: "x1", entity_type: TAG, op: "update"});

      assert.deepStrictEqual(
        batch.rowKeys(),
        new Set([`${NOTE} x1`, `${TAG} x1`]),
      );
    });
  });

  describe("seal()", () => {
    it("takes the sequence number and becomes pending", () => {
      const batch = new Batch("notes");

      assert.isNull(batch.seq);
      assert.equal(batch.state, "open");

      batch.seal(7);

      assert.equal(batch.seq, 7);
      assert.equal(batch.state, "pending");
    });
  });
});
