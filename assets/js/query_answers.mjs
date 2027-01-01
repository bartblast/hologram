"use strict";

import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";
import Overlay from "./overlay.mjs";
import PageAnswers from "./page_answers.mjs";
import QueryCheck from "./query_check.mjs";
import QueryKernel from "./query_kernel.mjs";

// The answers to queries, with what a page's render answered taken into account (see PageAnswers).
// Unboxed, as QueryKernel gives them. Both a derived field and a read in an action are answered here.
export default class QueryAnswers {
  // The answer to the given normalized term reading no lazy type: the held rows it matches, unless a
  // page answered it and the tab hasn't caught up with that page. Then it's the rows the page answered
  // with, in their order, but for two kinds of rows, which are answered by whether they match now and
  // go where the term's order puts them: the ones changed after the page's render, and the ones this
  // client's own writes changed. Near an edge of the term's window such a row can be left out, since
  // the rows past the edge aren't known.
  static eager(term) {
    // A count has no rows a page could name.
    const answer =
      term.cardinality === "count" ? null : PageAnswers.answer(term);

    // An answer whose noted ids are gone is one LazyQueries let go of: the page took a type of the query
    // for a lazy one and this bundle doesn't, or the other way around, as around a deploy.
    if (answer === null || LocalDatabase.queryState(answer.key) === null) {
      return QueryKernel.run(term);
    }

    const {key, page, rootIds} = answer;

    $.noteOwnChanges(key, term);

    return QueryKernel.runIds(
      term,
      rootIds,
      new Set([
        ...LocalDatabase.queryOwnIds(key),
        ...page.changedIds(term.entity, rootIds),
      ]),
      LocalDatabase.queryOwnBatches(key),
      page,
    );
  }

  // Whether this client's own writes changed the answer a page still stands for, to a query reading no
  // lazy type. A confirmed one stays on top of the next page's answer too, unless that page says its
  // render read it.
  static hasOwnChanges() {
    return PageAnswers.eagerTerms().some(
      ([key]) => LocalDatabase.queryOwnIds(key).size > 0,
    );
  }

  // The answer to the given lazy term asking for one held row by its id (see DataLayer.#isHeldById).
  static heldById(term) {
    const answer = PageAnswers.answer(term);
    const id = term.filter[0][2];

    return answer === null || !answer.rootIds.includes(id)
      ? QueryKernel.run(term)
      : QueryKernel.runIds(term, [id], new Set(), [], answer.page);
  }

  // The answer to the given lazy term, which the rows noted under the given key answer (see
  // LocalDatabase.isQueryAnswered). The session can have told of rows since the page answered it, and
  // only the page's own came with every row related to them.
  static lazy(key, term) {
    const answer = PageAnswers.answer(term);

    $.noteOwnChanges(key, term);

    return QueryKernel.runIds(
      term,
      LocalDatabase.queryRootIds(key),
      LocalDatabase.queryOwnIds(key),
      LocalDatabase.queryOwnBatches(key),
      answer?.page ?? null,
      answer?.rootIds,
      LocalDatabase.queryValues(key),
    );
  }

  // Notes what this client's own pending writes change of the answer to the given term noted under the
  // given key, while they are told from the rows they were made on (see LocalDatabase.noteOwnRows).
  // Nothing is done when it can't be other than when this was last asked.
  static noteOwnChanges(key, term) {
    const types = QueryCheck.readTypes(term);

    if (!$.#ownBasisMoved(key, types)) {
      return;
    }

    const batches = LocalDatabase.uncoveredBatches(key, types);

    if (batches.length > 0) {
      LocalDatabase.noteOwnRows(
        key,
        QueryKernel.ownChanges(
          term,
          LocalDatabase.queryRootIds(key),
          batches,
          LocalDatabase.queryOwnBatches(key),
          LocalDatabase.queryValues(key),
        ),
        batches,
      );
    }
  }

  // Notes the same for every query reading no lazy type that a page's answer still stands for and that
  // was asked for. A page not on screen asks for nothing, and once a write is confirmed nothing tells
  // it from the rows it was made on.
  static notePageOwnChanges() {
    for (const [key, term] of PageAnswers.eagerTerms()) {
      // Gone when LazyQueries let go of it (see eager).
      if (LocalDatabase.queryState(key) !== null) {
        $.noteOwnChanges(key, term);
      }
    }
  }

  // Whether what this client's own pending writes change of the answer noted under the given key, to a
  // query reading the given types, can be other than when this was last asked: the answer, the held
  // rows, the types held whole or marked complete, or the writes changed. Working that out reads every
  // held row of the type once per batch.
  static #ownBasisMoved(key, types) {
    const before = LocalDatabase.ownBasis(key);

    const basis = [
      LocalDatabase.changes(),
      Model.generation(),
      ...types.map((type) => LocalDatabase.isTypeWhole(type)),
      ...types.map((type) => LocalDatabase.wasTypeSynced(type)),
      ...Overlay.foldedOf(types),
    ];

    LocalDatabase.noteOwnBasis(key, basis);

    return (
      before === null ||
      before.length !== basis.length ||
      basis.some((value, index) => value !== before[index])
    );
  }
}

const $ = QueryAnswers;
