"use strict";

// The numbers of the processes, which their PIDs are made from. A number is serial * 2^28 + id, with
// the id and serial of the PID, and the serial is overflow << 16 | home << 8 | spawner:
//
// - home: the slot of the thread the process runs on. Slot 0 is the page, and 1 to 255 are the web
//   workers.
// - spawner: the slot of the thread that spawned it.
// - overflow: how many times the id has started over at 0. It would have to reach 512 for a number to
//   be past the safe integers, which no page gets to.
//
// The id counts per pair of spawner and home. So no two threads can make the same number, although
// they don't ask each other, and the spawner knows the PID at once. The processes the page spawns for
// itself have the numbers from 3 on, with the serial 0.
//
// The root process of each thread has the id 0 of the pair of its slot with itself, see ofRoot(). It's the
// number 0 in the page. So every number tells the slot of its process.
export default class ProcessNumber {
  // The numbers below are the ones of the page's root process and standard output devices. The ids of the
  // processes of every other pair start here too.
  static FIRST_SPAWNED = 3;

  // The BEAM's local PID id is 28 bits (see list_to_pid/1).
  static ID_LIMIT = 2 ** 28;

  // The index of the next process by the pair of its slots, see slotPair(). A pair has none before its
  // first process.
  static #nextIndexes = new Map();

  // The number of the process with the given index among the ones of its pair of slots.
  static encode(spawnerSlot, homeSlot, index) {
    const id = index % $.ID_LIMIT;
    const overflow = Math.floor(index / $.ID_LIMIT);
    const serial = overflow * 2 ** 16 + homeSlot * 2 ** 8 + spawnerSlot;

    return serial * $.ID_LIMIT + id;
  }

  // The home slot of a pair made by slotPair().
  static homeOfPair(pair) {
    return pair >>> 8;
  }

  static homeSlot(number) {
    return ($.#serial(number) >>> 8) & 0xff;
  }

  // The index that encode() was given for the number.
  static index(number) {
    const overflow = $.#serial(number) >>> 16;

    return overflow * $.ID_LIMIT + (number % $.ID_LIMIT);
  }

  // The number for a new process.
  static next(spawnerSlot, homeSlot) {
    const pair = $.slotPair(spawnerSlot, homeSlot);
    const index = $.#nextIndexes.get(pair) ?? $.FIRST_SPAWNED;
    $.#nextIndexes.set(pair, index + 1);

    return $.encode(spawnerSlot, homeSlot, index);
  }

  // The number of the root process of the thread with the given slot.
  static ofRoot(slot) {
    return $.encode(slot, slot, 0);
  }

  static reset() {
    $.#nextIndexes.clear();
  }

  // The two slots as one number, the low 16 bits of the serial.
  static slotPair(spawnerSlot, homeSlot) {
    return (homeSlot << 8) | spawnerSlot;
  }

  // How many numbers next() has given for the pair of slots.
  static spawnCount(pair) {
    return ($.#nextIndexes.get(pair) ?? $.FIRST_SPAWNED) - $.FIRST_SPAWNED;
  }

  static spawnerSlot(number) {
    return $.#serial(number) & 0xff;
  }

  static #serial(number) {
    return Math.floor(number / $.ID_LIMIT);
  }
}

const $ = ProcessNumber;
