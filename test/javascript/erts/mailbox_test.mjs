"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import ERTS from "../../../assets/js/erts.mjs";
import Mailbox from "../../../assets/js/erts/mailbox.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

function buildRef(number) {
  return Type.reference(ERTS.nodeTable.CLIENT_NODE, 0, [number, 0, 0]);
}

describe("Mailbox", () => {
  const a = Type.atom("a");
  const b = Type.atom("b");
  const c = Type.atom("c");
  const d = Type.atom("d");
  const p1 = Type.atom("p1");
  const p2 = Type.atom("p2");
  const p3 = Type.atom("p3");

  let mailbox;

  beforeEach(() => {
    mailbox = new Mailbox();
  });

  function add(...messages) {
    for (const message of messages) {
      mailbox.add(message);
    }
  }

  function addPriority(...messages) {
    for (const message of messages) {
      mailbox.add(message, true);
    }
  }

  function assertMessages(messages) {
    assert.deepStrictEqual(mailbox.toArray(), messages);
    assert.strictEqual(mailbox.length, messages.length);
  }

  // Checks the messages the receive sees from the cursor on, with undefined for the end.
  function assertNext(messages) {
    for (const message of messages) {
      assert.strictEqual(mailbox.peek(), message);
      mailbox.next();
    }
  }

  function skip(count) {
    for (let i = 0; i < count; ++i) {
      mailbox.next();
    }
  }

  function take(message, ref) {
    return mailbox.take((candidate) => candidate === message, ref);
  }

  it("is empty at first", () => {
    assertMessages([]);
    assert.isUndefined(mailbox.peek());
  });

  describe("add()", () => {
    it("puts an ordinary message at the end", () => {
      add(a, b, c);

      assertMessages([a, b, c]);
    });

    it("keeps the message itself, not a copy", () => {
      const message = Type.list([Type.integer(1)]);
      add(message);

      assert.strictEqual(mailbox.peek(), message);
    });

    it("puts a priority message behind the other priority ones, ahead of the ordinary ones", () => {
      add(a);
      addPriority(p1, p2);
      add(b);
      addPriority(p3);

      assertMessages([p1, p2, p3, a, b]);
    });

    it("puts an ordinary message behind the priority ones when there are no others", () => {
      addPriority(p1);
      add(a);
      addPriority(p2);
      add(b);

      assertMessages([p1, p2, a, b]);
    });

    it("of an ordinary message leaves the cursor where it is", () => {
      add(a);
      skip(1);
      add(b, c);

      assert.strictEqual(mailbox.peek(), b);
    });

    it("of a priority message makes it the next one after the other priority ones, and then the receive goes on where it was", () => {
      for (const [count, expected] of [
        [0, [p1, p2, p3, a, b]],
        [1, [p2, p3, a, b]],
        [2, [p3, a, b]],
        [3, [p3, b]],
        [4, [p3]],
      ]) {
        mailbox = new Mailbox();
        addPriority(p1, p2);
        add(a, b);
        skip(count);

        addPriority(p3);

        assertNext([...expected, undefined]);
        assertMessages([p1, p2, p3, a, b]);
      }
    });

    it("of messages of both kinds at the end shows the priority one first", () => {
      add(a);
      skip(1);

      add(b);
      addPriority(p1);

      assertNext([p1, b, undefined]);
    });
  });

  describe("next() and peek()", () => {
    it("go through the messages in order", () => {
      add(a, b);
      addPriority(p1);

      assertNext([p1, a, b, undefined]);
    });

    it("next() skips a priority message that arrived since the last peek() at an ordinary one", () => {
      add(a, b);
      assert.strictEqual(mailbox.peek(), a);
      addPriority(p1);

      mailbox.next();

      assertNext([a, b, undefined]);
      assertMessages([p1, a, b]);
    });

    it("stay at the end, where the next message is seen", () => {
      add(a);
      skip(3);
      assert.isUndefined(mailbox.peek());

      add(b);

      assert.strictEqual(mailbox.peek(), b);
    });
  });

  describe("remove()", () => {
    it("takes out the first, a middle or the last message, and moves the cursor back to the first one", () => {
      for (const [count, rest] of [
        [0, [b, c]],
        [1, [a, c]],
        [2, [a, b]],
      ]) {
        mailbox = new Mailbox();
        add(a, b, c);
        skip(count);

        mailbox.remove();

        assertMessages(rest);
        assert.strictEqual(mailbox.peek(), rest[0]);

        add(d);

        assertMessages([...rest, d]);
      }
    });

    it("takes out the only message", () => {
      add(a);

      mailbox.remove();

      assertMessages([]);
      assert.isUndefined(mailbox.peek());

      add(b);

      assertMessages([b]);
      assert.strictEqual(mailbox.peek(), b);
    });

    it("takes out a priority message that arrived since the last peek() at an ordinary one", () => {
      add(a, b);
      skip(1);
      assert.strictEqual(mailbox.peek(), b);
      addPriority(p1);

      mailbox.remove();

      assertMessages([a, b]);
      assertNext([a, b, undefined]);
    });

    it("moves the cursor back to the first message of both kinds", () => {
      add(a, b);
      addPriority(p1, p2);
      skip(3);

      mailbox.remove();

      assertNext([p1, p2, a, undefined]);
    });

    it("keeps the place of the next priority message", () => {
      for (const [count, rest] of [
        [0, [p2, p3, a, b]],
        [1, [p1, p3, a, b]],
        [2, [p1, p2, p3, b]],
        [3, [p1, p2, p3, a]],
      ]) {
        mailbox = new Mailbox();
        add(a, b);
        addPriority(p1, p2);
        skip(count);

        mailbox.remove();
        addPriority(p3);

        assertMessages(rest);
      }
    });

    it("puts a priority message first once the other priority ones are taken out", () => {
      add(a);
      addPriority(p1, p2);
      mailbox.remove();
      mailbox.remove();

      addPriority(p3);

      assertMessages([p3, a]);
    });

    it("takes nothing out at the end, and moves the cursor back to the first message", () => {
      add(a, b);
      skip(2);

      mailbox.remove();

      assertMessages([a, b]);
      assert.strictEqual(mailbox.peek(), a);
    });
  });

  it("reset() moves the cursor back to the first message", () => {
    add(a, b);
    addPriority(p1, p2);
    skip(3);

    mailbox.reset();

    assertNext([p1, p2, a, b, undefined]);
  });

  describe("take()", () => {
    it("takes out the first message that matches and returns true", () => {
      add(a, b, c);

      assert.isTrue(mailbox.take((message) => message !== a));

      assertMessages([a, c]);
    });

    it("returns false and takes nothing out when no message matches", () => {
      assert.isFalse(take(b));

      add(a);

      assert.isFalse(take(b));
      assertMessages([a]);
    });

    it("looks at the priority messages first", () => {
      add(a);
      addPriority(p1);

      assert.isTrue(mailbox.take(() => true));
      assertMessages([a]);
    });

    it("starts at the cursors without a marker", () => {
      add(a, b, a);
      skip(1);

      assert.isTrue(take(a, buildRef(1)));
      assertMessages([a, b]);

      skip(1);

      assert.isFalse(take(a, buildRef(1)));
      assertMessages([a, b]);
    });

    it("starts at the cursor of each queue", () => {
      addPriority(p1);
      add(a, b);
      skip(2);
      addPriority(p2);

      const seen = [];
      mailbox.take((message) => {
        seen.push(message);
        return false;
      });

      assert.deepStrictEqual(seen, [p2, b]);
    });

    it("moves the cursors back to the first message, with and without a match", () => {
      for (const [taken, rest] of [
        [b, [p1, p2, a]],
        [c, [p1, p2, a, b]],
      ]) {
        mailbox = new Mailbox();
        addPriority(p1, p2);
        add(a, b);
        skip(3);

        assert.strictEqual(take(taken), taken === b);

        assertNext([...rest, undefined]);
      }
    });

    it("moves the cursors back to the first message from the end", () => {
      addPriority(p1);
      add(a);
      skip(2);

      assert.isFalse(take(a));

      assertNext([p1, a, undefined]);
    });

    it("of the only message leaves next() and remove() working", () => {
      for (const action of ["next", "remove"]) {
        mailbox = new Mailbox();
        add(a);
        take(a);

        mailbox[action]();
        add(b);

        assert.strictEqual(mailbox.peek(), b);
        assertMessages([b]);
      }
    });

    it("keeps the place of the next priority message", () => {
      for (const [taken, rest] of [
        [p1, [p2, p3, a]],
        [p2, [p1, p3, a]],
        [a, [p1, p2, p3]],
      ]) {
        mailbox = new Mailbox();
        add(a);
        addPriority(p1, p2);

        take(taken);
        addPriority(p3);

        assertMessages(rest);
      }
    });
  });

  describe("markers", () => {
    const ref = buildRef(1);

    // Makes a marker at the end of the mailbox, bound to the reference.
    function mark(markerRef = ref) {
      mailbox.bindMarker(mailbox.reserveMarker(), markerRef);
    }

    // Checks the messages a receive with the marker of the reference sees.
    function assertSeen(messages, markerRef = ref) {
      mailbox.reset();
      mailbox.useMarker(markerRef);
      assertNext([...messages, undefined]);
    }

    it("skip the older messages of both kinds", () => {
      add(a, b);
      addPriority(p1, p2);
      mark();
      add(c);
      addPriority(p3);

      assertSeen([p3, c]);
      assertMessages([p1, p2, p3, a, b, c]);
    });

    it("skip the older messages when there are only ones of one kind", () => {
      for (const isPriority of [false, true]) {
        mailbox = new Mailbox();
        mailbox.add(a, isPriority);
        mark();
        add(c);
        addPriority(p3);

        assertSeen([p3, c]);
      }
    });

    it("let the message at the cursor be removed, and the next receive starts at the first message", () => {
      add(a);
      mark();
      add(b, c);
      mailbox.useMarker(ref);
      mailbox.next();

      mailbox.remove();

      assertMessages([a, b]);
      assert.strictEqual(mailbox.peek(), a);
    });

    it("show a priority message that arrives after useMarker() next, and then the receive goes on where it was", () => {
      add(a);
      addPriority(p1);
      mark();
      add(b, c);
      mailbox.useMarker(ref);
      mailbox.next();

      addPriority(p2);

      assertNext([p2, c, undefined]);
    });

    it("keep their place when messages are taken out", () => {
      // The marker is after p2 and b.
      for (const [taken, expected] of [
        [[a], [p3, c, d]],
        [[b], [p3, c, d]],
        [
          [b, a],
          [p3, c, d],
        ],
        [
          [a, b],
          [p3, c, d],
        ],
        [[c], [p3, d]],
        [[d], [p3, c]],
        [[p1], [p3, c, d]],
        [[p2], [p3, c, d]],
        [
          [p2, p1],
          [p3, c, d],
        ],
        [[p3], [c, d]],
        [[a, b, c, d, p1, p2, p3], []],
      ]) {
        mailbox = new Mailbox();
        add(a, b);
        addPriority(p1, p2);
        mark();
        add(c, d);
        addPriority(p3);

        taken.forEach(take);

        assertSeen(expected);
      }
    });

    it("keep their place when remove() takes out the message they stand at", () => {
      add(a, b);
      mark();
      skip(1);
      mailbox.remove();
      add(c);

      assertSeen([c]);
    });

    it("keep their place when all the older messages are taken out before a new one arrives", () => {
      add(a);
      addPriority(p1);
      mark();
      take(a);
      take(p1);
      add(b);
      addPriority(p2);

      assertSeen([p2, b]);
    });

    it("take() doesn't look at the older messages", () => {
      add(a);
      addPriority(p1);
      mark();
      add(b);
      addPriority(p2);

      const seen = [];
      const isTaken = mailbox.take((message) => {
        seen.push(message);
        return false;
      }, ref);

      assert.isFalse(isTaken);
      assert.deepStrictEqual(seen, [p2, b]);
      assertNext([p1, p2, a, b, undefined]);
    });

    it("take() takes out a message that arrived after the marker, a priority one too", () => {
      for (const [taken, rest] of [
        [b, [p1, p2, a]],
        [p2, [p1, a, b]],
      ]) {
        mailbox = new Mailbox();
        add(a);
        addPriority(p1);
        mark();
        add(b);
        addPriority(p2);

        assert.isTrue(take(taken, ref));

        assertMessages(rest);
        assertNext([...rest, undefined]);
      }
    });

    it("take() starts at the marker also when the cursors are past it", () => {
      add(a);
      mark();
      add(b, c);
      skip(3);

      assert.isTrue(take(b, ref));

      assertMessages([a, c]);
      assert.strictEqual(mailbox.peek(), a);
    });

    it("each have a place of their own", () => {
      const ref2 = buildRef(2);
      add(a);
      mark();
      add(b);
      mark(ref2);
      add(c);

      assertSeen([b, c]);
      assertSeen([c], ref2);

      mailbox.reset();

      // Both stand at the same node now, and both have to move when it's taken out.
      take(b);
      take(a);
      take(c);
      add(d);

      assertSeen([d]);
      assertSeen([d], ref2);
    });

    it("reserveMarker() gives null when the mailbox is empty", () => {
      assert.isNull(mailbox.reserveMarker());
      assert.deepStrictEqual(mailbox.markers, []);
    });

    it("bindMarker() does nothing for null", () => {
      mailbox.bindMarker(null, ref);
      add(a);

      assertSeen([a]);
    });

    it("bindMarker() drops the marker when the term isn't a reference", () => {
      add(a);
      mark();
      const marker = mailbox.reserveMarker();

      mailbox.bindMarker(marker, b);

      assert.notInclude(mailbox.markers, marker);
      assert.lengthOf(mailbox.markers, 1);
      assertSeen([]);

      // It isn't there any more, so this drops nothing.
      mailbox.bindMarker(marker, b);

      assertSeen([]);
    });

    it("bindMarker() doesn't bring back a marker the limit has dropped", () => {
      add(a);
      const marker = mailbox.reserveMarker();

      for (let i = 0; i < 8; ++i) {
        mailbox.reserveMarker();
      }

      mailbox.bindMarker(marker, ref);

      assert.lengthOf(mailbox.markers, 8);
      assertSeen([a]);
    });

    it("useMarker() of a copy of the reference looks at all the messages", () => {
      add(a);
      mark();
      add(b);

      assertSeen([a, b], buildRef(1));
    });

    it("useMarker() of a reference without a marker leaves the cursor where it is", () => {
      add(a, b);
      mark();
      mailbox.reserveMarker();
      skip(1);

      mailbox.useMarker(buildRef(2));

      assert.strictEqual(mailbox.peek(), b);
    });

    it("clearMarker() drops only the marker of the reference", () => {
      const ref2 = buildRef(2);
      add(a);
      mark();
      mark(ref2);

      mailbox.clearMarker(ref);

      assertSeen([a]);
      assertSeen([], ref2);
    });

    it("clearMarker() of a reference without a marker does nothing", () => {
      add(a);
      mark();

      mailbox.clearMarker(buildRef(2));

      assertSeen([]);
    });

    it("a ninth one drops the oldest one that isn't bound", () => {
      add(a);
      const refs = [1, 2, 3, 4, 5, 6].map(buildRef);
      refs.slice(0, 3).forEach((markerRef) => mark(markerRef));
      const unbound1 = mailbox.reserveMarker();
      const unbound2 = mailbox.reserveMarker();
      refs.slice(3).forEach((markerRef) => mark(markerRef));
      assert.lengthOf(mailbox.markers, 8);

      const ninth = mailbox.reserveMarker();

      assert.lengthOf(mailbox.markers, 8);
      assert.notInclude(mailbox.markers, unbound1);
      assert.include(mailbox.markers, unbound2);
      assert.include(mailbox.markers, ninth);
      refs.forEach((markerRef) => assertSeen([], markerRef));
    });

    it("a ninth one drops the oldest one when all are bound", () => {
      add(a);
      const refs = [1, 2, 3, 4, 5, 6, 7, 8, 9].map(buildRef);

      refs.forEach((markerRef) => mark(markerRef));

      assert.lengthOf(mailbox.markers, 8);
      assertSeen([a], refs[0]);
      refs.slice(1).forEach((markerRef) => assertSeen([], markerRef));
    });
  });
});
