"use strict";

// The stamps this client authors as column revisions: microseconds since 1970, the same number
// Hologram.DB.Clock authors on the server. It stays under JavaScript's 53-bit safe integer until
// the year 2255. The unit cannot change on one tier alone: the server stores a client's stamp
// exactly as authored, compares it against its own by value and reads the time of the write from
// it. Date.now() has only milliseconds, so the last three digits count the stamps taken within one.
//
// The receive rule is what makes a stamp usable as an optimistic-concurrency baseline. The clock
// is advanced past every revision that arrives, so a stamp authored here is above everything this
// client has seen. A write's base_revisions is then simply what the local row holds - equality
// means the client saw the revision the row still carries, and a stamp of its own can never collide
// with one it was told about.
//
// No lock around #last: JavaScript runs the read and the write of it with nothing interleaving.

export default class Clock {
  static #last = 0;

  // Where the clock stands, which is what gets written down beside a frame's rows and beside a
  // batch's number. A page load reads it back and observes it, so the first stamp of the new load
  // is above every stamp the previous one issued or was told about - the invariant "a column's
  // revision never decreases" is what would otherwise break across a restart, since a fresh clock
  // starts from the wall clock alone and a wall clock can be set backwards.
  static last() {
    return Clock.#last;
  }

  // Advances the clock past the given stamp, so every stamp authored afterwards is above it.
  static observe(stamp) {
    Clock.#last = Math.max(Clock.#last, stamp);
  }

  // Forgets every stamp authored and observed so far.
  static reset() {
    Clock.#last = 0;
  }

  // Returns the next stamp, above every stamp already authored or observed and at or above the
  // current wall clock.
  static stamp() {
    Clock.#last = Math.max(Clock.#last + 1, Date.now() * 1000);

    return Clock.#last;
  }
}
