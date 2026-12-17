"use strict";

const Erlang_Fixture = {
  // Start no_comments/1
  "no_comments/1": (x) => {
    return x;
  },
  // End no_comments/1
  // Deps: []

  // Start single_comment/0
  // This function has a single comment line.
  "single_comment/0": () => {
    return 1;
  },
  // End single_comment/0
  // Deps: []

  // Start multiple_comments/2
  // First comment line.
  // Second comment line.
  "multiple_comments/2": (a, b) => {
    return a + b;
  },
  // End multiple_comments/2
  // Deps: []

  // Start with_async/1
  "with_async/1": (fun) => {
    return fun(1);
  },
  // End with_async/1
  // Deps: []

  // Start async with_async/1
  // This function awaits its callback.
  "with_async@async/1": async (fun) => {
    return await fun(1);
  },
  // End async with_async/1

  // Start a<b/1
  "a<b/1": (fun) => {
    return fun(1);
  },
  // End a<b/1
  // Deps: []

  // Start async a<b/1
  "a<b@async/1": async (fun) => {
    return await fun(1);
  },
  // End async a<b/1

  // Start not_implemented/0
  // End not_implemented/0
};

export default Erlang_Fixture;
