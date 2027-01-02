"use strict";

// Given by the runtime (see provideDeps()). This class is in a script of its own, and imports of
// them would put a second copy of the runtime's state in it.
let Bitstring = null;
let Type = null;

// A file or a directory that is open for reading (see FileSystem.openFile()). It reads only the part it's
// asked for, so a file of any size can be read without having it in memory.
//
// Nothing is held in the browser while a file of the app is open, so each call finds the file that is at the
// path then. A file that was deleted gives "enoent", and one that was replaced is read as the new one. A
// dropped file is read in sequence from a stream that is kept until the file is closed (see
// DroppedFileReader), so there a change can show only in later reads.
//
// Positions and sizes are BigInts, as a position can be past the integers that a JS number holds. The
// functions that give a promise give the terms of the file module. On a closed file, each gives "einval".
export default class OpenFile {
  // The last position the BEAM can move to.
  static #MAX_POSITION = 2n ** 63n - 1n;

  isClosed = false;

  #position = 0n;
  #source;

  // The source is what the file system gives for the path:
  //
  //   - close() lets go of what the reads keep.
  //   - error(reason) makes the error to throw for a reason.
  //   - guard(operation) gives the term of the operation, or the {error, Reason} of what it throws.
  //   - info() gives what FileSystem.info() does.
  //   - read(from, to) gives an ArrayBuffer with that part of the file, as far as the file has it. It's for
  //     the reads from the current position, which mostly come one after another.
  //   - readAt(from, to) does the same for a read from any other position.
  //   - size() gives the size the file has now, as a number.
  constructor(source) {
    this.#source = source;
  }

  // Gives the class the runtime's classes it uses, before its first use.
  static provideDeps(deps) {
    ({Bitstring, Type} = deps);
  }

  close() {
    this.isClosed = true;
    this.#source.close();
  }

  // Gives the same as FileSystem.info().
  info() {
    return this.#run(() => this.#source.info());
  }

  // Reads from the current position and moves it past what was read. Gives {ok, Binary}, which has fewer
  // bytes than asked for when the file ends before, or eof when there are none.
  read(size) {
    return this.#run(async () => {
      const buffer = await this.#source.read(...$.#range(this.#position, size));

      this.#position += BigInt(buffer.byteLength);

      return $.#content(buffer);
    });
  }

  // Does the same as read() from the given position, and leaves the current one as it is.
  readAt(position, size) {
    return this.#run(async () => {
      if (position < 0n || position > $.#MAX_POSITION) {
        throw this.#source.error("einval");
      }

      return $.#content(await this.#source.readAt(...$.#range(position, size)));
    });
  }

  // Moves the position, which can be past the end of the file, and gives {ok, Position}. The offset counts
  // from the start of the file ("bof"), the current position ("cur") or the end of the file ("eof").
  // It has to fit in 64 bits, as the BEAM gives "badarg" for any other.
  seek(origin, offset) {
    return this.#run(async () => {
      const position = (await this.#originPosition(origin)) + offset;

      if (position < 0n) {
        throw this.#source.error("einval");
      }

      if (position > $.#MAX_POSITION) {
        throw this.#source.error("eoverflow");
      }

      this.#position = position;

      return Type.tuple([Type.atom("ok"), Type.integer(position)]);
    });
  }

  static #content(buffer) {
    return buffer.byteLength === 0
      ? Type.atom("eof")
      : Type.tuple([
          Type.atom("ok"),
          Bitstring.fromBytes(new Uint8Array(buffer)),
        ]);
  }

  async #originPosition(origin) {
    switch (origin) {
      case "bof":
        return 0n;

      case "cur":
        return this.#position;

      case "eof":
        return BigInt(await this.#source.size());
    }
  }

  // A number past 2^53 isn't exact, but no file is that big, so it's still past the end.
  static #range(position, size) {
    return [Number(position), Number(position + size)];
  }

  #run(operation) {
    return this.#source.guard(async () => {
      if (this.isClosed) {
        throw this.#source.error("einval");
      }

      return operation();
    });
  }
}

const $ = OpenFile;
