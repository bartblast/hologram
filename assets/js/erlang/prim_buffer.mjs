"use strict";

import Bitstring from "../bitstring.mjs";
import ERTS from "../erts.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

// These are the functions the BEAM has in C, the module's other functions are compiled. The BEAM raises
// their errors with no error_info.
//
// The reference of a buffer leads to an object with:
//   * chunks - the queued byte arrays, which aren't changed, since binaries share them
//   * isLocked - whether the buffer is locked
//   * pending - the room small writes are joined in before they're queued
//   * pendingSize - how many bytes of pending are taken
//   * size - how many bytes the buffer holds, the pending ones included
//
// The chunks are split the way the BEAM splits them, as read_iovec/2 gives them one by one.

const Erlang_Prim_Buffer = {
  // Removes the given number of bytes from the front of the buffer, which has to hold that many, and
  // returns them as an array of chunks.
  // Start _dequeue/2
  "_dequeue/2": (buffer, size) => {
    const {chunks} = buffer;
    const removed = [];

    let missing = size;

    while (missing > 0) {
      const head = chunks[0];

      if (head.length > missing) {
        removed.push(head.subarray(0, missing));
        chunks[0] = head.subarray(missing);
        missing = 0;
      } else {
        removed.push(chunks.shift());
        missing -= head.length;
      }
    }

    buffer.size -= size;

    return removed;
  },
  // End _dequeue/2
  // Deps: []

  // Queues the pending small writes as one chunk.
  // Start _enqueue_pending/1
  "_enqueue_pending/1": (buffer) => {
    if (buffer.pendingSize > 0) {
      buffer.chunks.push(buffer.pending.slice(0, buffer.pendingSize));
      buffer.pendingSize = 0;
    }
  },
  // End _enqueue_pending/1
  // Deps: []

  // Returns the buffer of the reference, or null for a term that isn't a reference of one.
  // Start _get_buffer/1
  "_get_buffer/1": (term) => {
    if (!Type.isReference(term)) {
      return null;
    }

    const object = ERTS.nativeObjectRegistry.get(term);

    return object?.[Symbol.for("hologram.prim_buffer")] === true
      ? object
      : null;
  },
  // End _get_buffer/1
  // Deps: []

  // Removes the number of bytes given as a term from the front of the buffer of the reference, and
  // returns them as an array of chunks. Returns null, and removes nothing, when the reference isn't one
  // of a buffer, or the term isn't an integer from 0 to the buffer's size.
  // Start _take/2
  "_take/2": (ref, size) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null || !Type.isInteger(size) || size < 0) {
      return null;
    }

    Erlang_Prim_Buffer["_enqueue_pending/1"](buffer);

    return size > buffer.size
      ? null
      : Erlang_Prim_Buffer["_dequeue/2"](buffer, Number(size));
  },
  // End _take/2
  // Deps: [:prim_buffer._dequeue/2, :prim_buffer._enqueue_pending/1, :prim_buffer._get_buffer/1]

  // Start copying_read/2
  "copying_read/2": (ref, size) => {
    const chunks = Erlang_Prim_Buffer["_take/2"](ref, size);

    if (chunks === null) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "copying_read",
        [ref, size],
        null,
      );
    }

    const bytes = new Uint8Array(Number(size));
    let offset = 0;

    for (const chunk of chunks) {
      bytes.set(chunk, offset);
      offset += chunk.length;
    }

    return Bitstring.fromBytes(bytes);
  },
  // End copying_read/2
  // Deps: [:prim_buffer._take/2]

  // Start find_byte_index/2
  "find_byte_index/2": (ref, needle) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (
      buffer === null ||
      !Type.isInteger(needle) ||
      needle < 0 ||
      needle > 255
    ) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "find_byte_index",
        [ref, needle],
        null,
      );
    }

    Erlang_Prim_Buffer["_enqueue_pending/1"](buffer);

    const byte = Number(needle);
    let offset = 0;

    for (const chunk of buffer.chunks) {
      const index = chunk.indexOf(byte);

      if (index !== -1) {
        return Type.tuple([Type.atom("ok"), Type.integer(offset + index)]);
      }

      offset += chunk.length;
    }

    return Type.atom("not_found");
  },
  // End find_byte_index/2
  // Deps: [:prim_buffer._enqueue_pending/1, :prim_buffer._get_buffer/1]

  // Start new/0
  "new/0": () =>
    ERTS.registerNativeObject({
      // The registry also holds other native objects, so the functions that take the reference check
      // the kind.
      [Symbol.for("hologram.prim_buffer")]: true,
      chunks: [],
      isLocked: false,
      pending: new Uint8Array(2048),
      pendingSize: 0,
      size: 0,
    }),
  // End new/0
  // Deps: []

  // Start peek_head/1
  "peek_head/1": (ref) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null || buffer.size === 0) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "peek_head",
        [ref],
        null,
      );
    }

    Erlang_Prim_Buffer["_enqueue_pending/1"](buffer);

    return Bitstring.fromBytes(buffer.chunks[0]);
  },
  // End peek_head/1
  // Deps: [:prim_buffer._enqueue_pending/1, :prim_buffer._get_buffer/1]

  // Start size/1
  "size/1": (ref) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null) {
      Interpreter.raiseBifError("badarg", "prim_buffer", "size", [ref], null);
    }

    return Type.integer(buffer.size);
  },
  // End size/1
  // Deps: [:prim_buffer._get_buffer/1]

  // Start skip/2
  "skip/2": (ref, size) => {
    if (Erlang_Prim_Buffer["_take/2"](ref, size) === null) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "skip",
        [ref, size],
        null,
      );
    }

    return Type.atom("ok");
  },
  // End skip/2
  // Deps: [:prim_buffer._take/2]

  // Start try_lock/1
  "try_lock/1": (ref) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null) {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "try_lock",
        [ref],
        null,
      );
    }

    if (buffer.isLocked) {
      return Type.atom("busy");
    }

    buffer.isLocked = true;

    return Type.atom("acquired");
  },
  // End try_lock/1
  // Deps: [:prim_buffer._get_buffer/1]

  // Start unlock/1
  "unlock/1": (ref) => {
    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null || !buffer.isLocked) {
      Interpreter.raiseBifError(
        buffer === null ? "badarg" : "lock_order_violation",
        "prim_buffer",
        "unlock",
        [ref],
        null,
      );
    }

    buffer.isLocked = false;

    return Type.atom("ok");
  },
  // End unlock/1
  // Deps: [:prim_buffer._get_buffer/1]

  // Like on the BEAM, the list is written in batches of 64 binaries, so the ones before a batch with a
  // wrong item stay in the buffer. Small batches are joined, since each chunk costs time in the reads.
  // Start write/2
  "write/2": (ref, iovec) => {
    const BATCH_LENGTH = 64;

    const raiseBadarg = () => {
      Interpreter.raiseBifError(
        "badarg",
        "prim_buffer",
        "write",
        [ref, iovec],
        null,
      );
    };

    const buffer = Erlang_Prim_Buffer["_get_buffer/1"](ref);

    if (buffer === null || !Type.isList(iovec)) {
      raiseBadarg();
    }

    const items = Type.listToArray(iovec);

    // The index of the tail of an improper list, which is its last item.
    const tailIndex = Type.isImproperList(iovec) ? items.length - 1 : Infinity;

    for (let start = 0; start < items.length; start += BATCH_LENGTH) {
      const end = start + BATCH_LENGTH;
      const batch = items.slice(start, end);

      // The BEAM looks at what follows the batch too.
      if (end >= tailIndex || !batch.every((item) => Type.isBinary(item))) {
        raiseBadarg();
      }

      const chunks = batch.map((item) => Bitstring.toBytes(item));
      const size = chunks.reduce((sum, chunk) => sum + chunk.length, 0);
      const {pending} = buffer;

      const isFull = buffer.pendingSize + size >= pending.length;

      if (isFull) {
        Erlang_Prim_Buffer["_enqueue_pending/1"](buffer);
      }

      if (isFull && size >= pending.length / 2) {
        buffer.chunks.push(...chunks.filter((chunk) => chunk.length > 0));
      } else {
        for (const chunk of chunks) {
          pending.set(chunk, buffer.pendingSize);
          buffer.pendingSize += chunk.length;
        }
      }

      buffer.size += size;
    }

    return Type.atom("ok");
  },
  // End write/2
  // Deps: [:prim_buffer._enqueue_pending/1, :prim_buffer._get_buffer/1]
};

export default Erlang_Prim_Buffer;
