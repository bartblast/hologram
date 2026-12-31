"use strict";

// The messages sent to a process (erts/process.mjs) that it hasn't received yet, with the cursor of
// its receive. The scheduler (erts/scheduler.mjs) decides when a receive starts, waits and ends.
//
// The messages are in a singly linked list, like the BEAM's: the priority ones, then the ordinary
// ones, each oldest first. So taking one out takes the same time wherever it is.
//
// A node of the list is a {message, isPriority, next} object, with next null in the last one. A
// position in the list is given as the node before it, so that the message there can be taken out,
// and so that a position at the end is the place of the message that arrives next.
//
// Fields:
// - head: a node with no message, which stays in front of the first one.
// - last: the last node. The head when there are no messages.
// - lastPriority: the node of the last priority message. The head when there's none.
// - cursor: the node before the message the receive looks at next (the save pointer). The head when no
//   receive is going on, unless the last one ended with an error raised by the fun of
//   prim_eval:'receive'/2, which leaves the cursor where it was, as on the BEAM.
// - length: how many messages there are.
export default class Mailbox {
  constructor() {
    this.head = {message: undefined, isPriority: true, next: null};
    this.last = this.head;
    this.lastPriority = this.head;
    this.cursor = this.head;
    this.length = 0;
  }

  // Adds the message, an ordinary one at the end, and a priority one behind the other priority ones,
  // ahead of the ordinary ones.
  //
  // A receive that is past the place of a priority message has to look at it too, so the cursor moves
  // back to it. Match and guard code can't send, so a compiled receive is never in the middle of looking
  // at a message here. The one of prim_eval:'receive'/2 can be, since it calls a fun to match. It then
  // skips the priority message, or removes it in place of the one that matched, and the BEAM does the
  // same.
  add(message, isPriority = false) {
    const previous = isPriority ? this.lastPriority : this.last;
    const node = {message, isPriority, next: previous.next};
    previous.next = node;
    ++this.length;

    if (this.last === previous) {
      this.last = node;
    }

    if (isPriority) {
      this.lastPriority = node;

      if (!this.cursor.isPriority) {
        this.cursor = previous;
      }
    }
  }

  // Moves the cursor to the next message. At the end it stays there: the fun that
  // prim_eval:'receive'/2 calls to match can take out the message the receive is looking at.
  next() {
    this.cursor = this.cursor.next ?? this.cursor;
  }

  // The message at the cursor, or undefined when the cursor is past the last message.
  peek() {
    return this.cursor.next?.message;
  }

  // Takes out the message at the cursor, and moves the cursor back to the first message. Takes nothing
  // out when the cursor is past the last message, for the reason given at next().
  remove() {
    if (this.cursor.next !== null) {
      this.removeAfter(this.cursor);
    }

    this.reset();
  }

  // Takes out the message after the given node. What stood at the removed node goes back to the one
  // before it.
  removeAfter(previous) {
    const node = previous.next;
    previous.next = node.next;
    --this.length;

    if (this.last === node) {
      this.last = previous;
    }

    if (this.lastPriority === node) {
      this.lastPriority = previous;
    }

    if (this.cursor === node) {
      this.cursor = previous;
    }
  }

  // Moves the cursor back to the first message.
  reset() {
    this.cursor = this.head;
  }

  // Takes out the first message for which matches() is true, without a receive. Returns whether there
  // was one. The cursor stays at its message, or goes to the next one when that message is taken out.
  take(matches) {
    for (let node = this.head; node.next !== null; node = node.next) {
      if (matches(node.next.message)) {
        this.removeAfter(node);
        return true;
      }
    }

    return false;
  }

  // The messages as an array, in the order a receive looks at them.
  toArray() {
    const messages = [];

    for (let node = this.head.next; node !== null; node = node.next) {
      messages.push(node.message);
    }

    return messages;
  }
}
