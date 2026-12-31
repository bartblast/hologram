"use strict";

import Type from "../type.mjs";

// How many markers a mailbox keeps, as on the BEAM. A marker is left behind when an error comes between
// its reserve and its clear, or when nothing receives on its reference. The limit gets rid of those.
const MAX_MARKERS = 8;

// The messages sent to a process (erts/process.mjs) that it hasn't received yet, with the place its
// receive has got to. The scheduler (erts/scheduler.mjs) decides when a receive starts, waits and ends.
//
// The priority messages and the ordinary ones are in queues of their own, each oldest first. A receive
// looks at the priority messages first, and each queue has a cursor of its own (together the BEAM's
// save pointer). So a priority message that arrives while the receive is among the ordinary ones is
// what it looks at next, and then it goes on at the ordinary message it was at. It doesn't look at the
// ordinary ones before that again, as on the BEAM.
//
// Match and guard code can't send, so a compiled receive is never in the middle of looking at a message
// when another one arrives. The one of prim_eval:'receive'/2 can be, since it calls a fun to match. When
// a priority message arrives while the fun looks at an ordinary one, the receive removes the priority
// message in place of the one that matched, or skips it and looks at the ordinary one again.
//
// A message is in the mailbox as soon as it's sent. The BEAM does the same when the process is scheduled
// out, or handles its signals, after the send. Otherwise its receive sees a priority message only when it
// runs out of the messages it has already. So a process that sends itself a priority message can get it
// earlier here, in a compiled receive after the send too, not only in the fun of prim_eval:'receive'/2.
//
// Both cursors are at the start of their queues when no receive is going on, unless the last one ended
// with an error raised by the fun of prim_eval:'receive'/2, which leaves them where they were.
//
// A marker lets a receive that matches a new reference skip the messages that were there before the
// reference was made, since none of them can have it. It's reserved before the reference is made, then
// bound to the reference, and the receive starts at the marker's place in both queues.
//
// A marker is a {ref, priority, ordinary} object: the reference, null until the marker is bound, and
// for each queue the node that was the last one when the marker was reserved.
export default class Mailbox {
  constructor() {
    // Oldest first.
    this.markers = [];

    this.priority = new Queue();
    this.ordinary = new Queue();
  }

  // How many messages there are.
  get length() {
    return this.priority.length + this.ordinary.length;
  }

  // Adds the message at the end of the priority messages or of the ordinary ones.
  add(message, isPriority = false) {
    (isPriority ? this.priority : this.ordinary).add(message);
  }

  // Binds the marker to the reference that was made after it was reserved. Drops the marker when the
  // term isn't a reference. Does nothing when reserveMarker() gave null.
  bindMarker(marker, ref) {
    if (marker === null) {
      return;
    }

    if (Type.isReference(ref)) {
      marker.ref = ref;
    } else {
      this.dropMarker(this.markers.indexOf(marker));
    }
  }

  // Drops the marker of the reference, if there's one.
  clearMarker(ref) {
    this.dropMarker(this.markers.findIndex((marker) => marker.ref === ref));
  }

  // The queue with the message the receive looks at next. The ordinary one when there's no such message.
  currentQueue() {
    return this.priority.cursor.next === null ? this.ordinary : this.priority;
  }

  // Drops the marker at the given index. Does nothing for -1.
  dropMarker(index) {
    if (index !== -1) {
      this.markers.splice(index, 1);
    }
  }

  // Moves on to the next message. Past the last message it stays there: the fun that
  // prim_eval:'receive'/2 calls to match can take out the message the receive is looking at.
  next() {
    const queue = this.currentQueue();
    queue.cursor = queue.cursor.next ?? queue.cursor;
  }

  // The message the receive looks at next, or undefined when it's past the last message.
  peek() {
    return this.currentQueue().cursor.next?.message;
  }

  // Takes out the message that peek() gives, and goes back to the first message. Takes nothing out past
  // the last message, for the reason given at next().
  remove() {
    const queue = this.currentQueue();

    if (queue.cursor.next !== null) {
      this.removeAfter(queue, queue.cursor);
    }

    this.reset();
  }

  // Takes the message after the given node out of the queue. The markers that stood at the removed node
  // go back to the one before it, like the queue's cursor.
  removeAfter(queue, previous) {
    const node = previous.next;
    queue.removeAfter(previous);

    for (const marker of this.markers) {
      if (marker.priority === node) {
        marker.priority = previous;
      } else if (marker.ordinary === node) {
        marker.ordinary = previous;
      }
    }
  }

  // Makes a marker after the messages that are there now, and returns it. Returns null when there are
  // none, since there's nothing to skip then. One marker too many drops the oldest one that isn't bound,
  // or else the oldest one.
  reserveMarker() {
    if (this.length === 0) {
      return null;
    }

    if (this.markers.length === MAX_MARKERS) {
      const unbound = this.markers.findIndex((marker) => marker.ref === null);
      this.dropMarker(Math.max(unbound, 0));
    }

    const marker = {
      ref: null,
      priority: this.priority.last,
      ordinary: this.ordinary.last,
    };

    this.markers.push(marker);

    return marker;
  }

  // Goes back to the first message.
  reset() {
    this.priority.cursor = this.priority.head;
    this.ordinary.cursor = this.ordinary.head;
  }

  // Takes out the first message for which matches() is true, without a receive. Returns whether there
  // was one. A receive stays at its message, or goes to the next one when that message is taken out.
  take(matches) {
    for (const queue of [this.priority, this.ordinary]) {
      const previous = queue.findBefore(matches);

      if (previous !== null) {
        this.removeAfter(queue, previous);
        return true;
      }
    }

    return false;
  }

  // The messages as an array: the priority ones, then the ordinary ones.
  toArray() {
    return [...this.priority.toArray(), ...this.ordinary.toArray()];
  }

  // Makes the receive start at the messages that came after the marker of the reference was reserved.
  // Does nothing when there's no such marker. The reference has to be the same object as the bound one.
  // A copy finds no marker, so the receive looks at all the messages.
  useMarker(ref) {
    const marker = this.markers.find((candidate) => candidate.ref === ref);

    if (marker !== undefined) {
      this.priority.cursor = marker.priority;
      this.ordinary.cursor = marker.ordinary;
    }
  }
}

// One of the two queues of a mailbox: a singly linked list, like the BEAM's. So taking a message out
// takes the same time wherever it is.
//
// A node of the list is a {message, next} object, with next null in the last one. A position in the list
// is given as the node before it, so that the message there can be taken out, and so that a position at
// the end is the place of the message that arrives next.
//
// Fields:
// - head: a node with no message, which stays in front of the first one.
// - last: the last node. The head when there are no messages.
// - cursor: the node before the message the receive looks at next in this queue.
// - length: how many messages there are.
class Queue {
  constructor() {
    this.head = {message: undefined, next: null};
    this.last = this.head;
    this.cursor = this.head;
    this.length = 0;
  }

  // Adds the message at the end.
  add(message) {
    const node = {message, next: null};
    this.last.next = node;
    this.last = node;
    ++this.length;
  }

  // The node before the first message for which matches() is true, or null when there's no such message.
  findBefore(matches) {
    for (let node = this.head; node.next !== null; node = node.next) {
      if (matches(node.next.message)) {
        return node;
      }
    }

    return null;
  }

  // Takes out the message after the given node. What stood at the removed node goes back to the one
  // before it. Only Mailbox.removeAfter() calls it, since the markers have to move too.
  removeAfter(previous) {
    const node = previous.next;
    previous.next = node.next;
    --this.length;

    if (this.last === node) {
      this.last = previous;
    }

    if (this.cursor === node) {
      this.cursor = previous;
    }
  }

  // The messages as an array, oldest first.
  toArray() {
    const messages = [];

    for (let node = this.head.next; node !== null; node = node.next) {
      messages.push(node.message);
    }

    return messages;
  }
}
