"use strict";

import {assert, defineRuntimeGlobals} from "../support/helpers.mjs";

import Mailbox from "../../../assets/js/erts/mailbox.mjs";
import Type from "../../../assets/js/type.mjs";

defineRuntimeGlobals();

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

  function take(message) {
    return mailbox.take((candidate) => candidate === message);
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

    it("leaves the cursor at its message, or moves it to the next one when that message is taken", () => {
      for (const [taken, expected] of [
        [a, c],
        [b, c],
        [c, d],
        [d, c],
      ]) {
        mailbox = new Mailbox();
        add(a, b, c, d);
        skip(2);

        assert.isTrue(take(taken));

        assert.strictEqual(mailbox.peek(), expected);
      }
    });

    it("leaves the cursor where it is among messages of both kinds", () => {
      for (const [count, taken, expected] of [
        [1, p1, [p2, a, b]],
        [1, p2, [a, b]],
        [1, a, [p2, b]],
        [2, p2, [a, b]],
        [3, p1, [b]],
        [3, p2, [b]],
        [3, a, [b]],
        [3, b, []],
      ]) {
        mailbox = new Mailbox();
        addPriority(p1, p2);
        add(a, b);
        skip(count);

        assert.isTrue(take(taken));

        assertNext([...expected, undefined]);
      }
    });

    it("of the last priority message leaves the place of the next one", () => {
      addPriority(p1);
      add(a, b);
      skip(2);

      take(p1);
      addPriority(p2);

      assertNext([p2, b, undefined]);
    });

    it("leaves the cursor at the end when it takes out the last message", () => {
      add(a, b);
      skip(2);

      take(b);
      assert.isUndefined(mailbox.peek());

      add(c);

      assert.strictEqual(mailbox.peek(), c);
      assertMessages([a, c]);
    });

    it("of the first message with no receive going on leaves the cursor at the first one", () => {
      add(a, b);

      take(a);

      assert.strictEqual(mailbox.peek(), b);
      assertMessages([b]);
    });

    it("of the message the receive looks at leaves next() and remove() working", () => {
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
});
