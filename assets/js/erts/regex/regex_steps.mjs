"use strict";

// Runs a recursive function written as a generator, and returns its result. The
// generator yields its calls of other such generators and gets their results
// back. The calls wait in a list and not on the JS stack, which deeply nested
// groups of a regex would overflow. An error thrown in any call ends the whole
// run.
export function runSteps(generator) {
  const calls = [generator];
  let result;

  while (calls.length > 0) {
    // eslint-disable-next-line hologram/no-term-field-access -- an iterator result, not a term
    const {done, value} = calls.at(-1).next(result);

    if (done) calls.pop();
    else calls.push(value);

    result = done ? value : undefined;
  }

  return result;
}
