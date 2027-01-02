"use strict";

// Reads a dropped file in sequence, from one stream that is kept between the reads.
//
// Firefox keeps the size a dropped file had at the drop, and cuts each slice to it. So a file that grew
// would seem to end there, while a stream of the whole file goes on to its real end. In Chrome and Safari
// it's the stream that stops at the size from its start, and a File taken later has the new size.
//
// At most one chunk of the stream is held here between the reads, apart from what the browser reads ahead.
export default class DroppedFileReader {
  // The errors a browser gives for a file that was deleted.
  static DELETED_ERRORS = ["AbortError", "NotFoundError"];

  // The position up to which a stream is started at the start of the file, and skips what is before the
  // position. One that starts at a slice would be cut in Firefox, but it skips nothing, so it's used for
  // the positions after this one.
  static #MAX_SKIP = 65_536;

  // What is left of the last chunk.
  #chunk = null;

  // The position at which a read came to the end of the file, until something is read.
  #endedAt = null;

  // The position at which a stream failed after it gave something, until something is read from there.
  #failedAt = null;

  // The File that the stream is of.
  #file = null;

  #getFile;

  // The position of the next byte that the stream gives.
  #position = 0;

  #reader = null;

  // How many bytes of the stream are still to be skipped.
  #skip = 0;

  // The function gives a promise of a File with what the file has now, as far as the browser tells.
  constructor(getFile) {
    this.#getFile = getFile;
  }

  // Rejects with the browser's error for a file that can't be read.
  static async check(file) {
    if (file.size > 0) {
      await file.slice(0, 1).arrayBuffer();

      return;
    }

    // Chrome gives the size 0 for a deleted file, and no error for a part of it. In Firefox a file with the
    // size 0 can have grown to any size since the drop, so only the first chunk is read.
    const reader = file.stream().getReader();

    try {
      await reader.read();
    } catch {
      await $.#throwReadError(file);
    } finally {
      reader.cancel().catch(() => {});
    }
  }

  close() {
    // A stream that failed rejects this too.
    this.#reader?.cancel().catch(() => {});

    this.#chunk = null;
    this.#reader = null;
  }

  // Gives an ArrayBuffer with that part of the file, as far as the file has it. It goes on with the stream
  // when the part starts where the last one ended, and starts a new one otherwise.
  async read(from, to) {
    const parts = [];
    let position = from;
    // Whether the stream was started by this call and gave nothing yet. Then its end is the one of the file.
    let isNew = false;
    // A stream that fails is replaced with a new one, as the file can have changed since it was started. In
    // Chrome the file can also change between giving the File and the first read, so a new stream that fails
    // is tried once more in each place.
    let isRetry = false;

    while (position < to) {
      let part;

      try {
        if (!this.#reader || this.#position !== position) {
          isNew = true;
          this.#start(await this.#getFile(), position);
        }

        part = await this.#take(to - position);

        if (!part && isNew) {
          // A part of a file that can't be read can be empty, so the end counts only when the file can be read.
          await $.check(this.#file);
        } else if (!part) {
          const file = await this.#getFileAtEnd();

          if (file && file.size > position) {
            isNew = true;
            this.#start(file, position);

            continue;
          }
        }
      } catch (error) {
        this.close();

        if (!isNew) {
          this.#failedAt = position;

          continue;
        }

        if (!isRetry) {
          isRetry = true;

          continue;
        }

        // What was read is given first, and the next read gives the error if it's still there.
        if (parts.length > 0) {
          break;
        }

        // A file that was read to its end before it was deleted is still at its end.
        if (
          this.#endedAt === position &&
          $.DELETED_ERRORS.includes(error.name)
        ) {
          break;
        }

        throw error;
      }

      if (!part) {
        // A stream that ended gives nothing more, so the next read starts a new one, as the file can grow. In
        // Firefox that shows only up to #MAX_SKIP, as the new stream starts at a slice after it.
        this.close();
        this.#endedAt = position;
        this.#failedAt = null;

        break;
      }

      parts.push(part);
      position += part.length;
      isNew = false;
      isRetry = false;
      this.#endedAt = null;
      this.#failedAt = null;
    }

    // Copied, as a part would keep its whole chunk in memory.
    const bytes = new Uint8Array(position - from);
    let offset = 0;

    for (const part of parts) {
      bytes.set(part, offset);
      offset += part.length;
    }

    return bytes.buffer;
  }

  // Gives null for a file that was deleted after the stream was started, as it was still read to its end.
  async #getFileAtEnd() {
    try {
      return await this.#getFile();
    } catch (error) {
      if ($.DELETED_ERRORS.includes(error.name)) {
        return null;
      }

      throw error;
    }
  }

  async #readChunk() {
    try {
      return await this.#reader.read();
    } catch {
      return $.#throwReadError(this.#file);
    }
  }

  #start(file, position) {
    this.close();

    // A slice past the size that Firefox keeps is empty, so after a failure it would look like the end.
    const isSkipping = position <= $.#MAX_SKIP || position === this.#failedAt;

    const source = isSkipping ? file : file.slice(position);

    this.#chunk = new Uint8Array(0);
    this.#file = file;
    this.#position = position;
    this.#reader = source.stream().getReader();
    this.#skip = isSkipping ? position : 0;
  }

  // Gives the next bytes of the stream, at most the given number, or null at its end.
  async #take(size) {
    while (this.#chunk.length === 0) {
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      const {done, value: bytes} = await this.#readChunk();

      if (done) {
        return null;
      }

      const skipped = Math.min(this.#skip, bytes.length);

      this.#chunk = bytes.subarray(skipped);
      this.#skip -= skipped;
    }

    const part = this.#chunk.subarray(0, size);

    this.#chunk = this.#chunk.subarray(part.length);
    this.#position += part.length;

    return part;
  }

  // Throws the error for a file whose stream failed. Chrome and Firefox give the same TypeError for every
  // cause, and only another way to read the file tells which one it is.
  static async #throwReadError(file) {
    // The whole file is read only when its size is 0, as Chrome gives no error for a part of it then.
    await (file.size === 0 ? file : file.slice(0, 1)).arrayBuffer();

    throw new DOMException("The stream failed", "NotReadableError");
  }
}

const $ = DroppedFileReader;
