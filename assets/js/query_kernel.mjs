"use strict";

import HologramRuntimeError from "./errors/runtime_error.mjs";
import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";
import Overlay from "./overlay.mjs";
import QueryCheck from "./query_check.mjs";
import SortKey from "./sort_key.mjs";
import StringOrder from "./string_order.mjs";

// The kernel the client answers its own queries with: the locked operator set evaluated over
// the rows as the wire spells them - plain values, dates and datetimes and times and enums and
// ids and uuids as strings.
//
// A filter is a list of clauses that all hold. A clause is a triple array - [name, operator,
// operand] - a disjunction, {or: alternatives}, holding when one of its alternatives does, each
// alternative a clause list of its own, or a quantifier, {quantifier, source, filter}, holding when
// any, none or all of the rows of a related set match its filter. An operand is a value or another
// attribute ({attribute: name}).
// A name - in a triple or an attribute operand - is an attribute, or a path: an array of the to-one
// relationships followed from the row and the attribute of the row they lead to, read out of the
// related type's table and missing when a reference is empty or names a row not held. Inside a
// quantifier's filter the row is the related one, and {outer: levels, name} names an attribute or a
// path of the row that many quantifiers out. A source is the array of relationships to the set -
// any relationships, then a to-many, an inverse set or a derived field holding rows, a set before
// the last link reading as the rows every path reaches - read on the row the quantifier is about,
// or {outer: levels, name} read on a row above.
//
// A derived field holding a value is computed from its definition - the model bakes it - wherever
// its name is read: a predicate's side, a path's end, a sort key. `concat` is null when an operand
// is, an `if` takes its else branch when its condition does not hold, a condition is true or false,
// never null, and a count counts the rows its source leads to from the row - the last link's rows
// of every row the links before it reach, each once - matched to its filter with the row as the row
// above, its bounds applied. A derived field holding rows holds its query's rows in its order with
// its bounds applied, the rows of the branch an `if` takes, or none for null. An included derived
// field holds its value, or its rows - a list, or one row or null - each row embedding what its
// definition and the include ask for. A derived enum compares and orders by its value's position
// among the declared ones. An integer a float field reads is widened, the way the database casts
// it, and an integer beside a float compares as a float for the same reason. A derived field the
// server states the values of (see QueryCheck.isStatedField) reads as the value it stated for the
// row, and is computed only for a row it stated none for.
//
// Hologram.Query.Interpreter is the reference it is pinned to, case for case, and that one is
// pinned to the database executor in turn. What is written twice is this small frozen surface,
// and neither writing is trusted on its own.
//
// Temporal values are held as the strings they are, one spelling per value - every datetime on the
// wire is UTC and every datetime and time is at one fractional precision - so equality is the
// strings' equality. A time of day also orders as its characters do. A date and a datetime do not
// once a year leaves 0 to 9999, its width and sign being the year's own, so they order by
// Model.compareTemporal, which is the attribute's declared type deciding, the way an enum's does.
//
// A row's server_created_seq and server_updated_seq order by LocalDatabase.orderingKey rather than
// as they read: this client's own row, or a row the server has not saved, goes at the newest end,
// and a number a page showed counts though the field reads null. A sort by one leaves out any
// other row whose number isn't known here, until it is. Only the ordering operators and sorting
// take that rule - an ordering operator holds only for a number final here or shown - while an
// equality judges the field as it reads. With nothing waiting it is the plain order.
//
// A sort puts null at the end, whether it is ascending or descending, as the database does. A row's
// server_created_at or server_updated_at reading null is the exception: it is a write the server
// hasn't confirmed, so a sort by one puts the row at the newest end - at the end when ascending, at
// the start when descending - its id ordering it among such rows. On the server the two are never
// null.
//
// What comes back is what the database holds, arranged - never boxed. A result row is a node
// pairing the stored row with what the query included of it, which is the shape the boxing
// boundary reads: entity structs are built from these, once per row, when a result leaves for
// a template.
const ORDERING_OPERATORS = ["<", "<=", ">", ">="];
const SERVER_TIMESTAMPS = ["server_created_at", "server_updated_at"];

export default class QueryKernel {
  // Runs the term over the database and returns what it evaluates to: nodes for a set, one node
  // or null for a single-result query, a number for a counting one.
  static run(term) {
    const context = QueryKernel.#newContext();
    const matched = QueryKernel.#matchedRows(term, context);

    switch (term.cardinality) {
      // A count counts what the query evaluates to, so the bounds apply before it is taken - and
      // never the order, which cannot change how many there are. A counting query carries no
      // includes either: an embedded entity cannot change how many there are of what holds it.
      case "count":
        return QueryKernel.#bound(matched, term).length;

      case "one": {
        const [row] = QueryKernel.#arrange(matched, term, context);

        return row ? QueryKernel.#node(row, term, context) : null;
      }

      default:
        return QueryKernel.#arrange(matched, term, context).map((row) =>
          QueryKernel.#node(row, term, context),
        );
    }
  }

  // Answers the term with the held rows of the given ids, in their order, rather than with the
  // rows it matches: nodes for a set, one node or null for a single-result query. A row not held
  // is left out. What each row includes is the term's, read over what is held now.
  //
  // The rows of the given own ids are the ones whose places this client's own writes changed, so each
  // is answered by whether it matches now, and goes where the term's order puts it among the others
  // (see #placeOwn). The given own batches are the ones these were told with.
  //
  // The given page rows tell what a page's render says of the held rows, for an answer that is the
  // page's:
  //
  // - `isAnswered(type, id)`: whether the row is as the page brought it, so the page brought its related
  //   rows too. It must not hold for a left out row, nor for one a pending write of this client names.
  // - `isForeignInverse(type, name)`: whether the page's server reverses something else under the
  //   inverse's name than this build does, so the page says nothing of the rows related by it here.
  // - `isLeftOut(type, id)`: whether the row isn't on the page though it would be, had the render read
  //   it. It must not hold for a row a pending write of this client names.
  //
  // A left out row isn't among the related rows of an answered one, included or read by a derived
  // field. That holds for the rows of the given ids and the ones reached from them through answered
  // rows only. A filter still reads every held row, a derived field's condition too, and so does a
  // derived field's query while a pending write names a type its filter reaches through other rows
  // (see #readsEveryRow).
  //
  // The given page ids are the ones the page answered with, when the ids can hold others: only those
  // came with the rows the term relates to them.
  //
  // The given values are the ones the server stated with the answer, by type, id and field (see
  // LocalDatabase.queryValues).
  static runIds(
    term,
    ids,
    ownIds = new Set(),
    ownBatches = [],
    pageRows = null,
    pageIds = ids,
    values = {},
  ) {
    const context =
      pageRows === null
        ? QueryKernel.#newContext(values)
        : QueryKernel.#pageContext(pageRows, values);

    const listed = ids
      .filter((id) => !ownIds.has(id))
      .map((id) => LocalDatabase.getRow(term.entity, id))
      .filter((row) => row !== null);

    const rows =
      ownIds.size === 0
        ? listed
        : QueryKernel.#placeOwn(
            listed,
            term,
            ids,
            ownIds,
            QueryKernel.#ownContext(term, ids, ownBatches, values),
          );

    const answered = new Set(pageIds);

    const node = (row) =>
      QueryKernel.#node(
        row,
        term,
        answered.has(row.id) ? context : QueryKernel.#everyRowContext(context),
      );

    if (term.cardinality === "one") {
      return rows.length > 0 ? node(rows[0]) : null;
    }

    return rows.map(node);
  }

  // The held rows of the set a chain of relationships reaches from the given row, each once, read
  // the way a quantifier's source reads them - for a permission check, which answers a quantifier
  // over relationships outside a run, by the inverses its rules read (see Model.checkedInverse).
  // None of the relationships may be a derived field to those rules: a set computed over the held
  // rows can hold ones the server's doesn't, which no check may answer by.
  static chainRows(row, entityType, chain) {
    const context = {...QueryKernel.#newContext(), isCheck: true};

    return QueryKernel.#chainRows(row, entityType, chain, context);
  }

  // The entity type is what an enum, date or datetime predicate is answered by: an enum's declared
  // value list decides which of two labels comes first, and a temporal type has its years compared
  // as numbers, so a caller that names its type gets the same answer run() gives. Left out, values
  // compare as they are spelled - and a path cannot be followed at all, since what its
  // relationships lead to is a fact about the type. Nor is a derived field computed, since whether
  // a name is one is a fact about the type too: it reads as the row holds it, which is nothing.
  //
  // No browser code calls it: it is how the tests reach filter evaluation one row at a time, apart
  // from the table, the order and the bounds a run adds.
  static matches(row, filter, entityType = null) {
    const context = QueryKernel.#newContext();

    if (
      (entityType === null || entityType === undefined) &&
      QueryKernel.#needsEntityType(filter)
    ) {
      throw new HologramRuntimeError(
        "a filter with a path or a quantifier needs the entity type of the rows it matches",
      );
    }

    const orders = QueryKernel.#ordersFor(entityType, filter);

    return QueryKernel.#matches(row, filter, context, orders, entityType);
  }

  // The rows whose places in the answer to the term the given pending batches' writes change, given
  // the ids the server answered it with, as id -> the batches that change the row's place, each applied
  // after the ones before it: a row of the answer that no longer matches or whose place in the order
  // moved, and a row out of it that matches only with the writes.
  //
  // What the writes change is asked, never only whether a row matches, since a row the server left out
  // can match over what is held: it can be outside the term's window. And only what the held rows
  // settle counts, whatever rows of lazy types aren't held: a row enters once it surely matches, and
  // leaves once it surely doesn't. So a row with a `none` by rows of a lazy type doesn't enter when the
  // last one held is gone, since another can be at the server: it comes once the server says. A row
  // that surely matches either way and that the writes move into the window also does, for why it was
  // out of the answer can't be told. The same holds for one that may have matched already, and that
  // the writes move, when the term skips rows. A row of the answer that surely doesn't match without
  // the writes is left as the server has it.
  //
  // The given own batches are the ones noted for the answer before, which can be confirmed since. The
  // given values are the ones the server stated with the answer (see runIds).
  static ownChanges(term, ids, batches, ownBatches = [], values = {}) {
    const listed = new Set(ids);
    const known = [...ownBatches, ...batches];

    const isSkipping = QueryKernel.#isSkipping(term);

    // The held rows with the first of the batches, one more each time.
    const standings = [...batches, null].map((_batch, count) =>
      Overlay.without(batches.slice(count), () =>
        QueryKernel.#standing(
          term,
          (id) => listed.has(id) || isSkipping,
          QueryKernel.#ownContext(term, ids, known, values),
        ),
      ),
    );

    const orders = QueryKernel.#orders(
      term.entity,
      term.sort.map(([name]) => name),
    );

    const moved = (id, before, after) =>
      QueryKernel.#compareRows(
        before.views.get(id),
        after.views.get(id),
        term.sort,
        orders,
      ) !== 0;

    const base = standings[0];
    const now = standings.at(-1);

    // A row out of the answer that may have matched without the writes didn't match or was past the
    // window's end, where no row is placed, unless it was skipped.
    const enters = (id) =>
      !listed.has(id) &&
      !base.sure.has(id) &&
      !(isSkipping && base.views.has(id) && moved(id, base, now));

    const leaves = (id) => !now.views.has(id);

    const changed = [
      ...[...base.views.keys()].filter(
        (id) => listed.has(id) && (leaves(id) || moved(id, base, now)),
      ),
      ...[...now.sure].filter(enters),
    ];

    const differs = (id, before, after) =>
      before.sure.has(id) !== after.sure.has(id) ||
      before.views.has(id) !== after.views.has(id) ||
      (listed.has(id) && before.views.has(id) && moved(id, before, after));

    return new Map(
      changed.map((id) => [
        id,
        batches.filter((_batch, index) =>
          differs(id, standings[index], standings[index + 1]),
        ),
      ]),
    );
  }

  // Every predicate triple of the filter, in order, the ones inside a disjunction's alternatives
  // and a quantifier's filter included, each name as its own level writes it.
  static triples(filter) {
    return filter.flatMap((clause) => {
      if (Array.isArray(clause)) {
        return [clause];
      }

      return "or" in clause
        ? clause.or.flatMap(QueryKernel.triples)
        : QueryKernel.triples(clause.filter);
    });
  }

  static #arrange(rows, term, context) {
    return QueryKernel.#bound(
      QueryKernel.#sort(
        QueryKernel.#numberedRows(rows, term.sort, term.entity),
        term.sort,
        term.entity,
        context,
      ),
      term,
    );
  }

  // A list ordered by a row's number leaves out a row whose number isn't known here yet, since
  // none of its places would hold once the number comes. It shows up when the number does, so the
  // rows the list already shows keep their order. This client's own rows and the ones the server
  // hasn't saved stay, at the newest end (see LocalDatabase.orderingKey).
  static #numberedRows(rows, keys, entityType) {
    const names = keys
      .map(([name]) => name)
      .filter(
        (name) =>
          LocalDatabase.isSequenceField(name) &&
          !Model.derivedField(entityType, name),
      );

    if (names.length === 0) {
      return rows;
    }

    return rows.filter((row) =>
      names.every(
        (name) => LocalDatabase.orderingKey(entityType, row, name)[0] !== 1,
      ),
    );
  }

  static #bound(rows, term) {
    // A bound can be a BigInt, which no array is long enough for it to tell from its Number.
    const skip = Number(term.skip ?? 0);

    return term.take === null || term.take === undefined
      ? rows.slice(skip)
      : rows.slice(skip, skip + Number(term.take));
  }

  // The rows a source chain leads to from the row: the last link's rows of every row the links
  // before it reach, each row once however many paths reach it. A row that no path reaches through
  // answered rows only is noted as detached, when the context tells (see #pageContext).
  static #chainRows(row, entityType, chain, context) {
    let reached = [{context, row}];
    let rowsType = entityType;

    for (const name of chain) {
      const linkedType = QueryKernel.#relatedType(rowsType, name, context);
      const linkedById = new Map();

      for (const current of reached) {
        const reading = QueryKernel.#detachingContext(current.context);

        const linkedRows = QueryKernel.#linkRows(
          current.row,
          rowsType,
          name,
          reading,
        );

        for (const linked of linkedRows) {
          const linkedContext = QueryKernel.#rowContext(
            linked,
            linkedType,
            reading,
          );

          const seen = linkedById.get(linked.id);

          if (seen === undefined) {
            linkedById.set(linked.id, {context: linkedContext, row: linked});
          } else if (seen.context.pageRows === null) {
            seen.context = linkedContext;
          }
        }
      }

      reached = [...linkedById.values()];
      rowsType = linkedType;
    }

    if (context.detached !== null) {
      for (const each of reached) {
        if (each.context.pageRows === null) {
          context.detached.add(each.row);
        }
      }
    }

    return reached.map((each) => each.row);
  }

  static #compare(left, right) {
    if (typeof left === "string" && typeof right === "string") {
      return StringOrder.compare(left, right);
    }

    const leftValue = Model.widened(left, right);
    const rightValue = Model.widened(right, left);

    if (leftValue < rightValue) {
      return -1;
    }

    return leftValue > rightValue ? 1 : 0;
  }

  // A BigInt no column can hold stays exact beside a Number, where === is never true, so that pair
  // is equal when each is at most the other, which NaN never is. A derived field's literal can be
  // one.
  static #equal(left, right) {
    const leftValue = Model.widened(left, right);
    const rightValue = Model.widened(right, left);

    const mixed =
      (typeof leftValue === "bigint" && typeof rightValue === "number") ||
      (typeof leftValue === "number" && typeof rightValue === "bigint");

    return mixed
      ? leftValue <= rightValue && leftValue >= rightValue
      : leftValue === rightValue;
  }

  // Missing values go at the end, whether the sort is ascending or descending, the way the database
  // places them, so a page reading its own rows shows them where the server put them, and a
  // descending sort taking the first few rows reads the highest values rather than the rows without
  // one.
  static #compareKeys(left, right, name, direction, order) {
    const leftValue = left[name] ?? null;
    const rightValue = right[name] ?? null;

    // An ordering key (see #sort) is never missing: its rank places what has no value.
    if (Array.isArray(leftValue)) {
      const result = QueryKernel.#compareOrderingKeys(
        leftValue,
        rightValue,
        order,
      );

      return direction === "desc" ? -result : result;
    }

    if (leftValue === null || rightValue === null) {
      if (leftValue === rightValue) {
        return 0;
      }

      return leftValue === null ? 1 : -1;
    }

    const result = QueryKernel.#compareValues(left, right, name, order);

    return direction === "desc" ? -result : result;
  }

  // Two keys of one rank compare their second places: a value by the field's order when it has
  // one, as a server timestamp does, and anything else - a number, an id standing in for one - as
  // it is.
  static #compareOrderingKeys(
    [leftRank, leftNumber],
    [rightRank, rightNumber],
    order,
  ) {
    if (leftRank !== rightRank) {
      return leftRank < rightRank ? -1 : 1;
    }

    if (leftNumber === null || rightNumber === null) {
      return 0;
    }

    if (leftRank === 0 && order) {
      return order(leftNumber, rightNumber);
    }

    if (leftNumber < rightNumber) {
      return -1;
    }

    return leftNumber > rightNumber ? 1 : 0;
  }

  static #compareRows(left, right, keys, orders) {
    for (const [name, direction] of keys) {
      const result = QueryKernel.#compareKeys(
        left,
        right,
        name,
        direction,
        orders[name],
      );

      if (result !== 0) {
        return result;
      }
    }

    return 0;
  }

  // A value ordered by a derived key is compared by that key and then by itself, which is the
  // pair of columns the database orders it by - the key carries the practical order, and the
  // value behind it settles what the key cannot, since the key is a bounded prefix of it. An
  // attribute no query orders by carries no key, and is compared as it is.
  //
  // An enum, a date and a datetime are compared by neither: each orders by the comparison its
  // declared type gives - an enum by its value's position in the declared list, which is the order
  // the database holds the type in, and a date or datetime by the day or instant it names.
  static #compareValues(left, right, name, order) {
    if (order) {
      return order(left[name], right[name]);
    }

    const sortName = Model.sortKeyField(name);

    if (sortName in left) {
      const result = QueryKernel.#compare(left[sortName], right[sortName]);

      if (result !== 0) {
        return result;
      }
    }

    return QueryKernel.#compare(left[name], right[name]);
  }

  // Whether a derived field's condition holds for the row, which is unsure only when the rows that
  // aren't held can change it.
  static #conditionHolds(row, clauses, entityType, context) {
    const orders = QueryKernel.#ordersFor(entityType, clauses);

    if (!context.tracksUnsure) {
      return QueryKernel.#matches(
        row,
        clauses,
        QueryKernel.#everyRowContext(context),
        orders,
        entityType,
      );
    }

    const {isPossible, isSure} = QueryKernel.#settled(
      row,
      clauses,
      context,
      orders,
      entityType,
    );

    if (isPossible() !== isSure) {
      context.isUnsure = true;
    }

    return isSure;
  }

  // The rows a definition of a derived field holding rows holds for the row: a query's rows in its
  // order with its bounds applied, only the first for one row, the rows of the branch an if takes,
  // or none for null. Asked for only the rows surely held, it leaves out what can't be told.
  static #definitionRows(definition, row, entityType, context) {
    if (context.onlySure && QueryKernel.#isDefinitionVague(definition)) {
      const certain = {...context, isUnsure: false, onlySure: false};

      const rows = QueryKernel.#definitionRows(
        definition,
        row,
        entityType,
        certain,
      );

      return certain.isUnsure ? [] : rows;
    }

    if ("if" in definition) {
      const holds = QueryKernel.#conditionHolds(
        row,
        definition.if,
        entityType,
        context,
      );

      return QueryKernel.#definitionRows(
        holds ? definition.then : definition.else,
        row,
        entityType,
        context,
      );
    }

    if ("query" in definition) {
      const term = definition.query;

      const rows = QueryKernel.#arrange(
        QueryKernel.#sourcedRows(row, entityType, term, context),
        term,
        context,
      );

      return term.cardinality === "one" ? rows.slice(0, 1) : rows;
    }

    return [];
  }

  // The derived field a chain's link goes by, or null: the tab's own, or, for a permission check,
  // the one its rules read (see Model.checkedDerivedField).
  static #derivedField(entityType, name, {isCheck}) {
    return isCheck
      ? Model.checkedDerivedField(entityType, name)
      : Model.derivedField(entityType, name);
  }

  static #derivedRows(row, entityType, name, context) {
    return QueryKernel.#definitionRows(
      QueryKernel.#derivedField(entityType, name, context).definition,
      row,
      entityType,
      context,
    );
  }

  // Computed once per row and name in a run, however many times the run reads it - a filter and a
  // sort over one count, an outer value read for every related row. A row a pending write folds is
  // a fresh object per read, so it is computed again rather than read stale.
  //
  // A value the server stated for the row is read as it is, and changes only once the server answers, so
  // a run telling what the rows that aren't held can change takes it as unsure.
  static #derivedValue(row, entityType, name, context) {
    let values = context.derivedMemo.get(row);

    if (values?.has(name)) {
      const {isUnsure, value} = values.get(name);
      context.isUnsure ||= isUnsure;

      return value;
    }

    const derived = Model.derivedField(entityType, name);

    const stated = QueryKernel.#isStated(entityType, name, context)
      ? QueryKernel.#statedValue(row, entityType, name, context)
      : undefined;

    const own = {
      ...context,
      isUnsure: stated !== undefined && context.tracksUnsure,
    };

    const value =
      stated === undefined
        ? Model.widenedTo(
            QueryKernel.#evaluated(derived.definition, row, entityType, own),
            derived.type,
          )
        : stated;

    context.isUnsure ||= own.isUnsure;

    if (!values) {
      values = new Map();
      context.derivedMemo.set(row, values);
    }

    values.set(name, {isUnsure: own.isUnsure, value});

    return value;
  }

  // The given context, or for a page's one a copy that notes the detached rows of a source of its own
  // (see #pageContext).
  static #detachingContext(context) {
    return context.pageRows === null
      ? context
      : {...context, detached: new Set()};
  }

  // The row a name is read off, its type, the field read there and the context its own related rows
  // are read with: the row itself for an attribute or a derived field, and for a path the row its
  // relationships lead to - none when a reference is empty or names a row the database does not
  // hold, since a fill arrives in pieces. A name of a row above is read on that row, the rows above
  // held nearest first.
  static #endOf(row, name, entityType, outer, context) {
    if (QueryKernel.#isOuter(name)) {
      const above = outer[name.outer - 1];

      return QueryKernel.#endOf(
        above.row,
        name.name,
        above.entityType,
        [],
        context,
      );
    }

    if (!Array.isArray(name)) {
      return {context, entityType, name, row};
    }

    let current = row;
    let currentContext = context;
    let currentType = entityType;

    for (const relationshipName of name.slice(0, -1)) {
      const targetId = current[`${relationshipName}_id`] ?? null;
      const targetType =
        Model.relationships(currentType)[relationshipName].type;

      current =
        targetId === null ? null : LocalDatabase.getRow(targetType, targetId);

      if (
        context.tracksUnsure &&
        targetId !== null &&
        QueryKernel.#isUnheld(targetType, targetId, context)
      ) {
        context.isUnsure = true;
      }

      if (current === null) {
        return {
          context,
          entityType: targetType,
          name: name[name.length - 1],
          row: null,
        };
      }

      currentContext = QueryKernel.#rowContext(
        current,
        targetType,
        currentContext,
      );

      currentType = targetType;
    }

    return {
      context: currentContext,
      entityType: currentType,
      name: name[name.length - 1],
      row: current,
    };
  }

  // What the end of a name holds: the attribute's value, a derived field's value computed on the
  // row, or null when the row a path leads to is missing.
  static #endValue(end) {
    if (end.row === null) {
      return null;
    }

    const derived =
      end.entityType === null || end.entityType === undefined
        ? null
        : Model.derivedField(end.entityType, end.name);

    return derived
      ? QueryKernel.#derivedValue(
          end.row,
          end.entityType,
          end.name,
          end.context,
        )
      : (end.row[end.name] ?? null);
  }

  // The context a filter is matched with, which reads every held row: the given one, or for a page's
  // one the context beside it (see #pageContext).
  static #everyRowContext(context) {
    return context.everyRow ?? context;
  }

  // The comparison a name's declared type orders its values by, where the ordinary one would put
  // them in another order than the database does, built once per run and only for the names that
  // need it - the ordering keys and the filtered attributes alike. An enum compares by its values'
  // positions in the list the type declares, and a date or datetime by the day or instant it
  // names. A name of any other type is absent, and its comparison is the ordinary one.
  static #orders(entityType, names) {
    const entry = Model.entry(entityType);
    const orders = {};

    for (const name of names) {
      const derived = Model.derivedField(entityType, name);

      const type =
        derived?.kind === "scalar" ? derived.type : entry.attributes[name];

      if (type === "date" || type === "datetime") {
        orders[name] = Model.compareTemporal;
      }

      const values =
        entry.attributes[name] === "enum"
          ? entry.enumValues[name]
          : derived?.kind === "scalar" && derived.type === "enum"
            ? derived.values
            : null;

      if (values) {
        const positions = new Map(values.map((label, index) => [label, index]));

        orders[name] = (left, right) =>
          QueryKernel.#compare(positions.get(left), positions.get(right));
      }
    }

    return orders;
  }

  // What an end of a filter's triple reads: its value, or for an ordering operator over a row's
  // number the number a list orders it by - null when that isn't one final here or shown, so the
  // operator does not hold (see orderingKey).
  static #filterValue(end, ordering) {
    if (
      !ordering ||
      end.row === null ||
      end.entityType === null ||
      end.entityType === undefined ||
      !LocalDatabase.isSequenceField(end.name) ||
      Model.derivedField(end.entityType, end.name)
    ) {
      return QueryKernel.#endValue(end);
    }

    const [rank, number] = LocalDatabase.orderingKey(
      end.entityType,
      end.row,
      end.name,
    );

    return rank === 0 ? number : null;
  }

  // A definition's expression on the row: strings joined, null when one of them is, an if's branch,
  // whether a condition holds, a name of the row, the number of rows a count reads, or a value.
  static #evaluated(definition, row, entityType, context) {
    if ("concat" in definition) {
      const values = definition.concat.map((operand) =>
        QueryKernel.#evaluated(operand, row, entityType, context),
      );

      return values.some((value) => value === null) ? null : values.join("");
    }

    if ("condition" in definition || "if" in definition) {
      const clauses = definition.condition ?? definition.if;

      const holds = QueryKernel.#conditionHolds(
        row,
        clauses,
        entityType,
        context,
      );

      if ("condition" in definition) {
        return holds;
      }

      return QueryKernel.#evaluated(
        holds ? definition.then : definition.else,
        row,
        entityType,
        context,
      );
    }

    if ("name" in definition) {
      return QueryKernel.#read(row, definition.name, entityType, [], context);
    }

    if ("query" in definition) {
      return QueryKernel.#bound(
        QueryKernel.#sourcedRows(row, entityType, definition.query, context),
        definition.query,
      ).length;
    }

    return definition.value;
  }

  // The held rows the ids filed for the row name. A pair naming a row the database does not hold is
  // passed over: a fill arrives in pieces, and a parent can be told about a child that has not
  // landed yet.
  static #heldTargets(entityType, name, row, table) {
    return Array.from(LocalDatabase.getTargetIds(entityType, name, row.id))
      .map((targetId) => table[targetId] ?? null)
      .filter((target) => target !== null);
  }

  // A relationship the query asked for is filled from the rest of the database - a to-one by
  // following the id its row carries, a to-many by reading the pairs it is the source of. A derived
  // field is computed from its definition. A row does not say what type it is, and does not need
  // to: the term reading it does.
  static #included(row, entityType, name, subTerm, context) {
    if (Model.derivedField(entityType, name)) {
      return QueryKernel.#includedDerived(
        row,
        entityType,
        name,
        subTerm,
        context,
      );
    }

    const inverses = Model.inverses(entityType);

    if (Object.hasOwn(inverses, name)) {
      return QueryKernel.#includedInverse(
        row,
        entityType,
        name,
        inverses[name],
        subTerm,
        context,
      );
    }

    const {toMany} = Model.relationships(entityType)[name];

    if (!toMany) {
      const table = LocalDatabase.getTable(subTerm.entity);
      const target = table[row[`${name}_id`]] ?? null;

      return target ? QueryKernel.#node(target, subTerm, context) : null;
    }

    return QueryKernel.#includedSet(
      QueryKernel.#relatedRows(row, entityType, name, context),
      subTerm,
      context,
    );
  }

  // An included derived field holding a value is the value its definition computes for the row. One
  // holding rows holds its definition's rows - a list, or one row or null - each row embedding what
  // the definition and the include ask for.
  static #includedDerived(row, entityType, name, subTerm, context) {
    if (subTerm === null) {
      return QueryKernel.#derivedValue(row, entityType, name, context);
    }

    const rowsTerm = Model.rowsTerm(entityType, name, subTerm);
    const reading = QueryKernel.#detachingContext(context);

    const nodes = QueryKernel.#derivedRows(row, entityType, name, reading).map(
      (derivedRow) => QueryKernel.#node(derivedRow, rowsTerm, reading),
    );

    return Model.derivedField(entityType, name).kind === "set"
      ? nodes
      : (nodes[0] ?? null);
  }

  // An inverse is read from where the relationship it reverses is stored. Of a to-one, it is the
  // related rows whose reference field names the row - read off the table, where a pending move
  // is already folded in. Of a to-many, it is the ids filed for the row itself, the overlay folding
  // in the pending edges of the related rows. A row whose reference is nil names no row, so it
  // belongs to no inverse. A single inverse is the one related row, the first by id while two
  // pending writes disagree about which.
  //
  // The reference kinds scan the related type's table once per parent row - a cost that grows
  // with rows times parents, acceptable at the sizes a client holds.
  static #includedInverse(row, entityType, name, inverse, subTerm, context) {
    const related = QueryKernel.#relatedRows(row, entityType, name, context);

    if (inverse.toMany) {
      return QueryKernel.#includedSet(related, subTerm, context);
    }

    const [first] = related.sort((left, right) =>
      QueryKernel.#compare(left.id, right.id),
    );

    return first ? QueryKernel.#node(first, subTerm, context) : null;
  }

  // A set of related rows, put through the clauses the include carries - filtered, ordered and
  // bounded like any other.
  static #includedSet(targets, subTerm, context) {
    const orders = QueryKernel.#ordersFor(subTerm.entity, subTerm.filter);
    const filterContext = QueryKernel.#everyRowContext(context);

    const matching = targets.filter((target) =>
      QueryKernel.#matches(
        target,
        subTerm.filter,
        filterContext,
        orders,
        subTerm.entity,
      ),
    );

    return QueryKernel.#arrange(matching, subTerm, context).map((target) =>
      QueryKernel.#node(target, subTerm, context),
    );
  }

  static #isOuter(name) {
    return (
      name !== null &&
      typeof name === "object" &&
      !Array.isArray(name) &&
      "outer" in name
    );
  }

  static #isAttribute(operand) {
    return (
      operand !== null &&
      typeof operand === "object" &&
      !Array.isArray(operand) &&
      "attribute" in operand
    );
  }

  // What a clause answered with the given reading context counts as in the given one.
  static #judged(holds, reading, context) {
    if (context.mode === null || !reading.isUnsure) {
      return holds;
    }

    context.isUnsure = true;

    return context.mode === "possibly";
  }

  static #leadsThroughDerived({entityType, hops}, context) {
    let type = entityType;

    return hops.some((name) => {
      const isDerived = !!QueryKernel.#derivedField(type, name, context);
      type = QueryKernel.#relatedType(type, name, context);

      return isDerived;
    });
  }

  // The context a run reads with that tells what the rows that aren't held can change. The given own
  // batches tell which rows this client made and deleted, confirmed or not. A row of the answer, whose
  // ids are given, isn't among the ones made here, since the server knew of it.
  static #ownContext(term, ids, ownBatches, values) {
    const writes = ownBatches.flatMap((batch) => batch.writes);

    const keys = (op) =>
      new Set(
        writes
          .filter((write) => write.op === op)
          .map((write) =>
            QueryKernel.#rowKey(write.entity_type, write.entity_id),
          ),
      );

    const created = keys("create");

    for (const id of ids) {
      created.delete(QueryKernel.#rowKey(term.entity, id));
    }

    return {
      ...QueryKernel.#newContext(values),
      created,
      deleted: keys("delete"),
      tracksUnsure: true,
    };
  }

  // The context that judges a row's match the other way around, for a clause that holds when the rows
  // it's about don't match.
  static #opposite(context) {
    switch (context.mode) {
      case "possibly":
        return {...context, mode: "surely"};

      case "surely":
        return {...context, mode: "possibly"};

      default:
        return context;
    }
  }

  // The rows one link of a source leads to from the row: the related row a to-one names, if the
  // database holds it, or the rows of a set.
  static #linkRows(row, entityType, name, context) {
    if (
      context.tracksUnsure &&
      QueryKernel.#isLinkUnsure(row, entityType, name, context)
    ) {
      context.isUnsure = true;
    }

    const relationship = Object.hasOwn(Model.relationships(entityType), name)
      ? Model.relationships(entityType)[name]
      : null;

    if (relationship && !relationship.toMany) {
      const targetId = row[`${name}_id`] ?? null;
      const target =
        targetId === null
          ? null
          : LocalDatabase.getRow(relationship.type, targetId);

      return target === null ? [] : [target];
    }

    return QueryKernel.#setRows(row, entityType, name, context);
  }

  // Whether a link of a source can lead to rows that aren't held. A set is whole when every row of its
  // type is held, or when this client made the row it is of, which nothing at the server names. A row's
  // own set is no different, as the server leaves out of it the rows of a lazy type that aren't held.
  // A derived field's own links are asked of when its rows are read.
  static #isLinkUnsure(row, entityType, name, context) {
    const id = row.id ?? null;

    if (id === null || Model.derivedField(entityType, name)) {
      return false;
    }

    const inverses = Model.inverses(entityType);

    const {toMany, type} = Object.hasOwn(inverses, name)
      ? {toMany: true, type: inverses[name].type}
      : Model.relationships(entityType)[name];

    if (!toMany) {
      const targetId = row[`${name}_id`] ?? null;

      return (
        targetId !== null && QueryKernel.#isUnheld(type, targetId, context)
      );
    }

    if (LocalDatabase.isTypeWhole(type)) {
      return false;
    }

    const isOwn =
      context.created.has(QueryKernel.#rowKey(entityType, id)) ||
      LocalDatabase.baseRow(entityType, id) === null;

    return (
      !isOwn ||
      (!Object.hasOwn(inverses, name) &&
        [...LocalDatabase.getTargetIds(entityType, name, id)].some((targetId) =>
          QueryKernel.#isUnheld(type, targetId, context),
        ))
    );
  }

  // Whether a row of the definition can be held by it or not depending on more than the row itself.
  static #isDefinitionVague(definition) {
    return (
      !("query" in definition) ||
      QueryKernel.#limit(definition.query) !== Infinity ||
      QueryKernel.#isSkipping(definition.query)
    );
  }

  static #isSkipping(term) {
    return Number(term.skip ?? 0) > 0;
  }

  // Whether the server states the named derived field's values, worked out once per run.
  static #isStated(entityType, name, context) {
    const key = `${entityType}/${name}`;

    if (!context.statedMemo.has(key)) {
      context.statedMemo.set(key, QueryCheck.isStatedField(entityType, name));
    }

    return context.statedMemo.get(key);
  }

  // How many rows the term answers at most.
  static #limit(term) {
    if (term.cardinality === "one") {
      return 1;
    }

    return term.take === null || term.take === undefined
      ? Infinity
      : Number(term.take);
  }

  // The held rows matching the term's filter, in no order.
  static #matchedRows(term, context) {
    const orders = QueryKernel.#ordersFor(term.entity, term.filter);

    return Object.values(LocalDatabase.getTable(term.entity)).filter((row) =>
      QueryKernel.#matches(row, term.filter, context, orders, term.entity),
    );
  }

  // The rows above are those a quantifier's filter can name, nearest first.
  static #matches(row, filter, context, orders, entityType, outer = []) {
    return filter.every((clause) => {
      if (Array.isArray(clause)) {
        const reading = QueryKernel.#reading(context);

        const holds = QueryKernel.#matchesTriple(
          row,
          clause,
          reading,
          orders,
          entityType,
          outer,
        );

        return QueryKernel.#judged(holds, reading, context);
      }

      if ("or" in clause) {
        return clause.or.some((alternative) =>
          QueryKernel.#matches(
            row,
            alternative,
            context,
            orders,
            entityType,
            outer,
          ),
        );
      }

      return QueryKernel.#matchesQuantifier(
        row,
        clause,
        context,
        entityType,
        outer,
      );
    });
  }

  // The related rows the source leads to - the last link's rows of every row the links before it
  // reach, each once, and none when they reach none - matched against the quantifier's filter, with
  // the row it is about as the first row above them.
  static #matchesQuantifier(row, clause, context, entityType, outer) {
    const start = Array.isArray(clause.source)
      ? {entityType, hops: clause.source, row}
      : {...outer[clause.source.outer - 1], hops: clause.source.name};

    const reading = QueryKernel.#reading(context);

    const chainRows = (chainContext) =>
      QueryKernel.#chainRows(
        start.row,
        start.entityType,
        start.hops,
        chainContext,
      );

    const read = chainRows(reading);
    const isOpen = context.mode !== null && reading.isUnsure;

    // Of the rows a derived field holds, only some can be told then.
    const related =
      isOpen && QueryKernel.#leadsThroughDerived(start, context)
        ? chainRows({...reading, onlySure: true})
        : read;

    const relatedType = start.hops.reduce(
      (type, hop) => QueryKernel.#relatedType(type, hop, context),
      start.entityType,
    );

    const innerOuter = [{entityType, row}, ...outer];
    const orders = QueryKernel.#ordersFor(
      relatedType,
      clause.filter,
      innerOuter,
    );

    const inner =
      clause.quantifier === "none" ? QueryKernel.#opposite(context) : context;

    const holds = (relatedRow) =>
      QueryKernel.#matches(
        relatedRow,
        clause.filter,
        inner,
        orders,
        relatedType,
        innerOuter,
      );

    if (isOpen) {
      context.isUnsure = true;
    }

    // A row that isn't held can be one more the quantifier is about: it can match or not.
    const mayHoldMore = isOpen && context.mode === "possibly";
    const mayFailMore = isOpen && context.mode === "surely";

    switch (clause.quantifier) {
      case "all":
        return !mayFailMore && related.every(holds);

      case "any":
        return mayHoldMore || related.some(holds);

      case "none": {
        const holdsNone = !mayFailMore && !related.some(holds);
        context.isUnsure ||= inner.isUnsure;

        return holdsNone;
      }
    }
  }

  // Another attribute of the same row, or one a path reaches, is read the way the predicate's own
  // side is, and compared by the predicate's attribute's order - two enums compare only when they
  // declare the same list, and two temporal values only when they are of one type, so one serves
  // both.
  static #matchesTriple(
    row,
    [name, operator, operand],
    context,
    orders,
    entityType,
    outer,
  ) {
    const order = orders[QueryKernel.#nameKey(name)];
    const ordering = ORDERING_OPERATORS.includes(operator);

    const value = QueryKernel.#isAttribute(operand)
      ? QueryKernel.#filterValue(
          QueryKernel.#endOf(
            row,
            operand.attribute,
            entityType,
            outer,
            context,
          ),
          ordering,
        )
      : operand;

    const end = QueryKernel.#endOf(row, name, entityType, outer, context);
    const sortName = Model.sortKeyField(end.name);

    // A row filed by ingest carries the key beside every string attribute, so the presence of
    // the field is what says "this is a string" - no model lookup.
    const pair =
      end.row !== null && sortName in end.row
        ? [end.row[sortName], end.row[end.name] ?? null]
        : null;

    return QueryKernel.#satisfies(
      operator,
      QueryKernel.#filterValue(end, ordering),
      value,
      order,
      pair,
    );
  }

  // The key a name's order is kept under - a path's names joined, which no attribute name can
  // spell, and a name of a row above marked with how far out it is.
  static #nameKey(name) {
    if (QueryKernel.#isOuter(name)) {
      return `^${name.outer}:${QueryKernel.#nameKey(name.name)}`;
    }

    return Array.isArray(name) ? name.join(".") : name;
  }

  // Whether the row of the given type and id can be one that isn't held. One this client deleted is
  // known to be gone. A whole place (see LocalDatabase.isTypeWhole) doesn't tell: a page's row can name
  // one made after that place, which the page didn't bring.
  static #isUnheld(type, id, context) {
    return (
      !LocalDatabase.wasTypeSynced(type) &&
      LocalDatabase.getRow(type, id) === null &&
      LocalDatabase.baseRow(type, id) === null &&
      !context.deleted.has(QueryKernel.#rowKey(type, id))
    );
  }

  // Whether a filter reads a path - on either side of a comparison, in any alternative - or holds a
  // quantifier, which only a caller naming the rows' type can follow.
  static #needsEntityType(filter) {
    return filter.some((clause) => {
      if (Array.isArray(clause)) {
        const [name, _operator, operand] = clause;

        return (
          Array.isArray(name) ||
          (QueryKernel.#isAttribute(operand) &&
            Array.isArray(operand.attribute))
        );
      }

      return "or" in clause
        ? clause.or.some((alternative) =>
            QueryKernel.#needsEntityType(alternative),
          )
        : true;
    });
  }

  // The left names of a filter's own predicates, a disjunction's alternatives included - a
  // quantifier's filter is about another row.
  static #levelNames(filter) {
    return filter.flatMap((clause) => {
      if (Array.isArray(clause)) {
        return [clause[0]];
      }

      return "or" in clause ? clause.or.flatMap(QueryKernel.#levelNames) : [];
    });
  }

  // The context a run reads with, holding what it computes of derived fields - one per run, so
  // nothing computed is read by a later one.
  //
  // A filter is matched over the held rows, or, in the "surely" and "possibly" modes, whatever rows
  // aren't held: a row surely matches when none of them can change that, and possibly when one can make
  // it match. Reading something one of them can change marks the context unsure, in a run that tracks
  // this (see #ownContext). And a source can be read for only the rows it surely leads to (onlySure).
  // The page's context is told of at #pageContext.
  //
  // The given values are the ones the server stated of derived fields (see runIds).
  static #newContext(values = {}) {
    return {
      created: new Set(),
      deleted: new Set(),
      derivedMemo: new WeakMap(),
      detached: null,
      everyRow: null,
      everyRowMemo: new Map(),
      isCheck: false,
      isUnsure: false,
      mode: null,
      onlySure: false,
      pageRows: null,
      pageWide: null,
      statedMemo: new Map(),
      tracksUnsure: false,
      values,
    };
  }

  static #node(row, term, context) {
    const rowContext = QueryKernel.#rowContext(row, term.entity, context);
    const includes = {};

    for (const [name, subTerm] of Object.entries(term.include)) {
      includes[name] = QueryKernel.#included(
        row,
        term.entity,
        name,
        subTerm,
        rowContext,
      );
    }

    return {includes: includes, row: row};
  }

  // The orders a filter's own predicates compare by, keyed by the name each predicate is written
  // with - an attribute or a path, whose order is that of the attribute it ends at, on the row
  // the name is read on - the ones inside a disjunction's alternatives included. A quantifier's
  // filter is matched with orders of its own. A caller that names no type orders nothing by its
  // type, which is what the raw comparison already was.
  static #ordersFor(entityType, filter, outer = []) {
    if (entityType === null || entityType === undefined) {
      return {};
    }

    const orders = {};

    for (const name of QueryKernel.#levelNames(filter)) {
      const above = QueryKernel.#isOuter(name) ? outer[name.outer - 1] : null;
      const rowType = above ? above.entityType : entityType;
      const localName = above ? name.name : name;

      const declaringType = Array.isArray(localName)
        ? Model.pathTarget(rowType, localName.slice(0, -1))
        : rowType;

      const declaredName = Array.isArray(localName)
        ? localName[localName.length - 1]
        : localName;

      const declared = QueryKernel.#orders(declaringType, [declaredName]);

      if (declared[declaredName]) {
        orders[QueryKernel.#nameKey(name)] = declared[declaredName];
      }
    }

    return orders;
  }

  // The context an answer of a page is read with, given what the page says of the held rows (see
  // runIds): the related rows of the row it is for are read without the left out ones. A row that isn't
  // answered, and whatever is reached from it, is read with `everyRow` instead, as every filter is. That
  // one leaves nothing out, and computes derived fields of its own, since they can differ. While the
  // rows of a source are read, `detached` holds the ones reached only through rows that aren't answered,
  // and the ones of a query that reads every held row (see #readsEveryRow). And `pageWide` is this
  // context itself, for a copy made for one source to get back to.
  static #pageContext(pageRows, values) {
    const context = {
      ...QueryKernel.#newContext(values),
      everyRow: QueryKernel.#newContext(values),
      pageRows,
    };

    context.pageWide = context;

    return context;
  }

  // The given rows of an answer, in the order the server gave them, with the rows of the own ids that
  // match put among them, in the bounds of the term. The server's order stays as it is: an own row goes
  // ahead of the first row ordered after it.
  //
  // Where a row new to the answer would stand at an edge of its window, with more rows past it, can't
  // be told: the rows past it aren't held, and one of them can be the one standing there. So it's left
  // out, until the server says. The rows the writes left alone tell where the window starts, since a
  // row of the answer moved to its front says nothing of the ones skipped. One left out at the start
  // still takes a place there, so the new rows after it stand one further. A row the server put in
  // the window stays in it.
  static #placeOwn(listed, term, ids, ownIds, context) {
    const limit = QueryKernel.#limit(term);
    const isFull = ids.length >= limit;
    const isSkipping = QueryKernel.#isSkipping(term);

    const orders = QueryKernel.#ordersFor(term.entity, term.filter);

    const known = new Set(ids);

    // A row of the answer stays in it until it surely doesn't match, and another is in it only as long
    // as it surely does (see ownChanges).
    const belongs = (row) => {
      const {isPossible, isSure} = QueryKernel.#settled(
        row,
        term.filter,
        context,
        orders,
        term.entity,
      );

      return known.has(row.id) ? isPossible() : isSure;
    };

    const matched = [...ownIds]
      .map((id) => LocalDatabase.getRow(term.entity, id))
      .filter((row) => row !== null && belongs(row));

    const untouched = new Set(listed);
    const isNew = (row) => !known.has(row.id);

    const own = QueryKernel.#sort(
      [
        ...matched.filter((row) => !isNew(row)),
        ...QueryKernel.#numberedRows(
          matched.filter(isNew),
          term.sort,
          term.entity,
        ),
      ],
      term.sort,
      term.entity,
      context,
    );

    const ownViews = QueryKernel.#views(own, term.sort, term.entity, context);
    const placed = QueryKernel.#views(listed, term.sort, term.entity, context);

    // With an order that rows not held can change, no place can be told, so the rows of the answer
    // stay where the server put them.
    if (context.isUnsure) {
      const left = new Set([...listed, ...matched].map((row) => row.id));

      return ids
        .filter((id) => left.has(id))
        .map((id) => LocalDatabase.getRow(term.entity, id));
    }

    const sortOrders = QueryKernel.#orders(
      term.entity,
      term.sort.map(([name]) => name),
    );

    let leftOutAtStart = 0;

    for (const each of ownViews) {
      const next = placed.findIndex(
        ({view}) =>
          QueryKernel.#compareRows(each.view, view, term.sort, sortOrders) < 0,
      );

      const index = next === -1 ? placed.length : next;

      if (isNew(each.row)) {
        if (
          isSkipping &&
          !placed.slice(0, index).some(({row}) => untouched.has(row))
        ) {
          leftOutAtStart += 1;

          continue;
        }

        if (
          (isFull && index === placed.length) ||
          index + leftOutAtStart >= limit
        ) {
          continue;
        }
      }

      placed.splice(index, 0, each);
    }

    return placed.slice(0, limit).map(({row}) => row);
  }

  // The context a clause reads the rows with: the given one, or in a mode one of its own, which tells
  // whether the clause read something unsure.
  static #reading(context) {
    return context.mode === null
      ? context
      : {...context, isUnsure: false, mode: null};
  }

  // The context the related rows of a row reached with the given one are read with (see #pageContext).
  static #rowContext(row, entityType, context) {
    if (context.pageRows === null) {
      return context;
    }

    return !context.detached?.has(row) &&
      context.pageRows.isAnswered(entityType, row.id)
      ? context.pageWide
      : context.everyRow;
  }

  static #rowKey(type, id) {
    return `${type} ${id}`;
  }

  // Whether the row surely matches the filter, and whether it may (see #newContext).
  static #settled(row, filter, context, orders, entityType, outer = []) {
    const judge = (mode) => {
      const judging = {...context, isUnsure: false, mode};

      const holds = QueryKernel.#matches(
        row,
        filter,
        judging,
        orders,
        entityType,
        outer,
      );

      return {holds, isUnsure: judging.isUnsure};
    };

    const {holds, isUnsure} = judge("surely");

    return {
      isPossible: () => holds || (isUnsure && judge("possibly").holds),
      isSure: holds,
    };
  }

  static #read(row, name, entityType, outer, context) {
    return QueryKernel.#endValue(
      QueryKernel.#endOf(row, name, entityType, outer, context),
    );
  }

  // Whether a derived field's query of an answered row reads every held row all the same: while a
  // pending batch of this client names a type its filter reaches through other rows. The page can
  // bring only the rows the filter matched at the server, and a write of such a row can make another
  // one match, which the page had no reason to bring, nor the rows under it. A write of the filtered
  // row itself needs none of this, since a row a pending write names is never left out. The derived
  // fields its source goes through read every held row too.
  static #readsEveryRow(term, context) {
    if (context.pageRows === null) {
      return false;
    }

    let reads = context.everyRowMemo.get(term);

    if (reads === undefined) {
      reads = QueryCheck.filterTypes(term).some((type) =>
        Overlay.namesType(type),
      );

      context.everyRowMemo.set(term, reads);
    }

    return reads;
  }

  // The rows of a set, without the ones a page left out when the context is a page's (see runIds). A page
  // of a server that reverses something else under the name brought the rows of another set, so it left
  // none out of this one.
  static #relatedRows(row, entityType, name, context) {
    const rows = QueryKernel.#heldRelatedRows(row, entityType, name, context);

    if (
      context.pageRows === null ||
      context.pageRows.isForeignInverse(entityType, name)
    ) {
      return rows;
    }

    const type = QueryKernel.#relatedType(entityType, name, context);

    return rows.filter(({id}) => !context.pageRows.isLeftOut(type, id));
  }

  // The held rows of a set - an inverse of a to-one read off the related table by the reference field,
  // so a pending move is already folded in, an inverse of a to-many and a stored to-many read off
  // the ids filed for the row. An inverse of a to-many that only the rules in force read under its
  // name has no ids filed, so it is read off the sets of the rows whose relationship it reverses. A
  // row not created yet has no id, so nothing is in any set of its - rather than every row whose
  // reference is empty too.
  static #heldRelatedRows(row, entityType, name, context) {
    if (row.id === null || row.id === undefined) {
      return [];
    }

    const inverse = context.isCheck
      ? Model.checkedInverse(entityType, name)
      : Model.own(Model.inverses(entityType), name);

    if (inverse !== undefined) {
      const table = LocalDatabase.getTable(inverse.type);

      if (!inverse.reference && inverse.isRedefined) {
        return Object.values(table).filter((candidate) =>
          LocalDatabase.getTargetIds(
            inverse.type,
            inverse.forward,
            candidate.id,
          ).has(row.id),
        );
      }

      if (!inverse.reference) {
        return QueryKernel.#heldTargets(entityType, name, row, table);
      }

      const referenceField = `${inverse.forward}_id`;

      return Object.values(table).filter(
        (candidate) => candidate[referenceField] === row.id,
      );
    }

    const {type} = Model.relationships(entityType)[name];

    return QueryKernel.#heldTargets(
      entityType,
      name,
      row,
      LocalDatabase.getTable(type),
    );
  }

  // The type of the rows a relationship or a derived field holding rows leads to.
  static #relatedType(entityType, name, context) {
    const derived = QueryKernel.#derivedField(entityType, name, context);

    return derived
      ? derived.entity
      : Model.pathTarget(entityType, [name], {isCheck: context.isCheck});
  }

  // The rows of a set - a relationship's, or the ones a derived field holding them holds.
  static #setRows(row, entityType, name, context) {
    return QueryKernel.#derivedField(entityType, name, context)
      ? QueryKernel.#derivedRows(row, entityType, name, context)
      : QueryKernel.#relatedRows(row, entityType, name, context);
  }

  // Every key of the order is spent before two rows are called equal, and the last of them is
  // always the id, so no two rows ever are. A derived key is computed once per row, onto a view of
  // the row the comparison reads.
  static #sort(rows, keys, entityType, context) {
    const orders = QueryKernel.#orders(
      entityType,
      keys.map(([name]) => name),
    );

    return QueryKernel.#views(rows, keys, entityType, context)
      .sort((left, right) =>
        QueryKernel.#compareRows(left.view, right.view, keys, orders),
      )
      .map(({row}) => row);
  }

  // Each of the rows with the view of it the comparison reads, as `{row, view}`.
  static #views(rows, keys, entityType, context) {
    const names = keys.map(([name]) => name);

    const derivedNames = names.filter((name) =>
      Model.derivedField(entityType, name),
    );

    const sequenceNames = names.filter(
      (name) =>
        LocalDatabase.isSequenceField(name) &&
        !Model.derivedField(entityType, name),
    );

    const timestampNames = names.filter(
      (name) =>
        SERVER_TIMESTAMPS.includes(name) &&
        !Model.derivedField(entityType, name),
    );

    return rows.map((row) => {
      if (
        derivedNames.length === 0 &&
        sequenceNames.length === 0 &&
        timestampNames.length === 0
      ) {
        return {row, view: row};
      }

      const view = {...row};

      if (derivedNames.length > 0) {
        const rowContext = QueryKernel.#rowContext(row, entityType, context);

        for (const name of derivedNames) {
          view[name] = QueryKernel.#derivedValue(
            row,
            entityType,
            name,
            rowContext,
          );
        }
      }

      // A row the server hasn't saved has no number, so its id - which counts up in the order
      // this client made its rows - stands in, and a descending order turns it around too.
      for (const name of sequenceNames) {
        const key = LocalDatabase.orderingKey(entityType, row, name);
        view[name] = key[0] === 3 ? [3, row.id] : key;
      }

      // A server timestamp a row reads as null is one the server hasn't set yet, so the row goes at
      // the newest end, with its id standing in among such rows the way it does for a number.
      for (const name of timestampNames) {
        const value = row[name] ?? null;
        view[name] = value === null ? [1, row.id] : [0, value];
      }

      return {row, view};
    });
  }

  // The value the server stated of the named derived field for the row, as the field holds it, or
  // undefined when it stated none.
  static #statedValue(row, entityType, name, {values}) {
    const byId = Model.own(values, entityType) ?? {};
    const byName = Model.own(byId, row.id) ?? {};
    const value = Model.own(byName, name);

    return Model.derivedField(entityType, name).type === "integer" &&
      typeof value === "string"
      ? BigInt(value)
      : value;
  }

  // Which held rows surely match the term's filter, and the views its order compares by the ones that
  // may match it and whose id is viewed, by id, read with the given context.
  static #standing(term, isViewed, context) {
    const orders = QueryKernel.#ordersFor(term.entity, term.filter);
    const sure = new Set();
    const viewed = [];

    for (const row of Object.values(LocalDatabase.getTable(term.entity))) {
      const {isPossible, isSure} = QueryKernel.#settled(
        row,
        term.filter,
        context,
        orders,
        term.entity,
      );

      if (isSure) {
        sure.add(row.id);
      }

      if (isViewed(row.id) && isPossible()) {
        viewed.push(row);
      }
    }

    const views = QueryKernel.#views(viewed, term.sort, term.entity, context);

    return {sure, views: new Map(views.map(({row, view}) => [row.id, view]))};
  }

  // The rows a derived field's query reads off the owner row, matched to its filter with the owner
  // as the row above them. A query that reads every held row for a pending write (see
  // #readsEveryRow) notes its rows as detached, so what is under them is read the same way. A row's
  // match is unsure only when the rows that aren't held can change what the whole filter comes to.
  static #sourcedRows(owner, ownerType, term, context) {
    const outer = [{entityType: ownerType, row: owner}];
    const orders = QueryKernel.#ordersFor(term.entity, term.filter, outer);

    const matching = context.onlySure
      ? {...context, mode: "surely", onlySure: false}
      : QueryKernel.#everyRowContext(context);

    const matches = (row, reading) =>
      QueryKernel.#matches(
        row,
        term.filter,
        reading,
        orders,
        term.entity,
        outer,
      );

    const matchesTracked = (row) => {
      const reading = {...matching, isUnsure: false};
      const holds = matches(row, reading);

      if (reading.isUnsure) {
        const {isPossible, isSure} = QueryKernel.#settled(
          row,
          term.filter,
          matching,
          orders,
          term.entity,
          outer,
        );

        context.isUnsure ||= isPossible() !== isSure;
      }

      return holds;
    };

    const isTracked = context.tracksUnsure && !context.onlySure;
    const readsEveryRow = QueryKernel.#readsEveryRow(term, context);

    const rows = QueryKernel.#chainRows(
      owner,
      ownerType,
      term.source.chain,
      readsEveryRow ? QueryKernel.#everyRowContext(context) : context,
    ).filter((row) =>
      isTracked ? matchesTracked(row) : matches(row, matching),
    );

    if (readsEveryRow && context.detached !== null) {
      for (const row of rows) {
        context.detached.add(row);
      }
    }

    return rows;
  }

  // Null is a value like any other to the equality family - an unset attribute is unequal to a
  // set one, and a list may name it - while an ordering line has no place to put one, so a
  // comparison passes over what is not there.
  static #satisfies(operator, value, operand, order, pair = null) {
    switch (operator) {
      case "!=":
        return !QueryKernel.#equal(value, operand);

      case "==":
        return QueryKernel.#equal(value, operand);

      case "in":
        return operand.some((element) => QueryKernel.#equal(value, element));

      case "not_in":
        return !operand.some((element) => QueryKernel.#equal(value, element));
    }

    // Only an attribute operand can be missing here - a literal null ordering operand is refused
    // when the query is built.
    if (value === null || operand === null) {
      return false;
    }

    // An exact search compares the characters, a loose one the folded forms - case, accents and the
    // letters a sort key spells out folded on both sides.
    switch (operator) {
      case "contains":
        return SortKey.fold(value).includes(SortKey.fold(operand));

      case "contains_exact":
        return value.includes(operand);

      case "starts_with":
        return SortKey.fold(value).startsWith(SortKey.fold(operand));

      case "starts_with_exact":
        return value.startsWith(operand);
    }

    const result = QueryKernel.#compareOrderingValues(
      value,
      operand,
      order,
      pair,
    );

    switch (operator) {
      case "<":
        return result < 0;

      case "<=":
        return result <= 0;

      case ">":
        return result > 0;

      case ">=":
        return result >= 0;
    }
  }

  // An enum, a date and a datetime compare by the order their declared type gives, and a string
  // by the pair its ordering sorts by - the key carries the order, and the value behind it settles
  // what the key cannot, since the key is a bounded prefix of it. Either way what sorts after a
  // value compares greater than it, which is what makes a bound a position in the list.
  static #compareOrderingValues(value, operand, order, pair) {
    if (order) {
      return order(value, operand);
    }

    if (pair === null) {
      return QueryKernel.#compare(value, operand);
    }

    const keyResult = QueryKernel.#compare(pair[0], SortKey.compute(operand));

    return keyResult === 0 ? QueryKernel.#compare(pair[1], operand) : keyResult;
  }
}
