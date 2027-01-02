"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ProcessNumber from "../../../assets/js/erts/process_number.mjs";

defineRuntimeGlobals();

describe("ProcessNumber", () => {
  beforeEach(() => {
    ProcessNumber.reset();
  });

  afterEach(() => {
    ProcessNumber.reset();
  });

  describe("encode()", () => {
    it("gives the index itself for a process the page spawned for itself", () => {
      assert.strictEqual(ProcessNumber.encode(0, 0, 3), 3);
      assert.strictEqual(ProcessNumber.encode(0, 0, 2 ** 28 - 1), 2 ** 28 - 1);
    });

    it("puts the slots in the serial", () => {
      assert.strictEqual(
        ProcessNumber.encode(1, 2, 3),
        ((2 << 8) | 1) * 2 ** 28 + 3,
      );
    });

    it("carries an index past 28 bits into the serial, above the slots", () => {
      assert.strictEqual(
        ProcessNumber.encode(0, 0, 2 ** 28 + 5),
        (1 << 16) * 2 ** 28 + 5,
      );

      assert.strictEqual(
        ProcessNumber.encode(1, 2, 2 ** 28 * 3),
        ((3 << 16) | (2 << 8) | 1) * 2 ** 28,
      );
    });

    it("gives a safe integer for the highest slots and overflow", () => {
      const number = ProcessNumber.encode(255, 255, 2 ** 37 - 1);

      assert.strictEqual(number, Number.MAX_SAFE_INTEGER);
    });
  });

  describe("homeSlot() and spawnerSlot()", () => {
    it("give the slots a number was made with", () => {
      for (const spawnerSlot of [0, 1, 7, 255]) {
        for (const homeSlot of [0, 1, 7, 255]) {
          for (const index of [3, 2 ** 28 - 1, 2 ** 28, 2 ** 37 - 1]) {
            const number = ProcessNumber.encode(spawnerSlot, homeSlot, index);

            assert.strictEqual(ProcessNumber.spawnerSlot(number), spawnerSlot);
            assert.strictEqual(ProcessNumber.homeSlot(number), homeSlot);
          }
        }
      }
    });

    it("give 0 for the page's root process and standard output devices", () => {
      for (const number of [0, 1, 2]) {
        assert.strictEqual(ProcessNumber.homeSlot(number), 0);
        assert.strictEqual(ProcessNumber.spawnerSlot(number), 0);
      }
    });
  });

  describe("homeOfPair()", () => {
    it("gives the home slot of the pair", () => {
      assert.strictEqual(
        ProcessNumber.homeOfPair(ProcessNumber.slotPair(1, 2)),
        2,
      );

      assert.strictEqual(
        ProcessNumber.homeOfPair(ProcessNumber.slotPair(255, 255)),
        255,
      );
    });
  });

  describe("index()", () => {
    it("gives back the index that was encoded", () => {
      for (const index of [0, 3, 2 ** 28 - 1, 2 ** 28, 2 ** 28 * 3 + 5]) {
        for (const [spawnerSlot, homeSlot] of [
          [0, 0],
          [1, 2],
          [255, 255],
        ]) {
          assert.strictEqual(
            ProcessNumber.index(
              ProcessNumber.encode(spawnerSlot, homeSlot, index),
            ),
            index,
          );
        }
      }
    });
  });

  describe("next()", () => {
    it("counts from 3 for the processes the page spawns for itself", () => {
      assert.strictEqual(ProcessNumber.next(0, 0), 3);
      assert.strictEqual(ProcessNumber.next(0, 0), 4);
    });

    it("counts each pair of spawner and home on its own", () => {
      ProcessNumber.next(0, 0);

      assert.strictEqual(
        ProcessNumber.next(1, 2),
        ProcessNumber.encode(1, 2, 3),
      );

      assert.strictEqual(
        ProcessNumber.next(2, 1),
        ProcessNumber.encode(2, 1, 3),
      );

      assert.strictEqual(
        ProcessNumber.next(1, 2),
        ProcessNumber.encode(1, 2, 4),
      );

      assert.strictEqual(ProcessNumber.next(0, 0), 4);
    });
  });

  describe("ofRoot()", () => {
    it("gives 0 for the page", () => {
      assert.strictEqual(ProcessNumber.ofRoot(0), 0);
    });

    it("gives a number that tells the slot, and that next() never gives", () => {
      for (const slot of [1, 2, 255]) {
        const number = ProcessNumber.ofRoot(slot);

        assert.strictEqual(number, ((slot << 8) | slot) * 2 ** 28);
        assert.strictEqual(ProcessNumber.homeSlot(number), slot);
        assert.isAbove(ProcessNumber.next(slot, slot), number);
      }
    });
  });

  describe("reset()", () => {
    it("starts every pair over", () => {
      ProcessNumber.next(0, 0);
      ProcessNumber.next(1, 2);

      ProcessNumber.reset();

      assert.strictEqual(ProcessNumber.next(0, 0), 3);

      assert.strictEqual(
        ProcessNumber.next(1, 2),
        ProcessNumber.encode(1, 2, 3),
      );
    });
  });

  describe("slotPair()", () => {
    it("gives the low 16 bits of the serial", () => {
      assert.strictEqual(ProcessNumber.slotPair(0, 0), 0);
      assert.strictEqual(ProcessNumber.slotPair(1, 2), 0x201);
      assert.strictEqual(ProcessNumber.slotPair(255, 255), 0xffff);
    });
  });

  describe("spawnCount()", () => {
    it("counts the numbers given for the pair of slots", () => {
      const pair = ProcessNumber.slotPair(1, 2);

      assert.strictEqual(ProcessNumber.spawnCount(pair), 0);

      ProcessNumber.next(1, 2);
      ProcessNumber.next(1, 2);
      ProcessNumber.next(2, 1);

      assert.strictEqual(ProcessNumber.spawnCount(pair), 2);
    });
  });
});
