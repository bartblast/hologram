"use strict";

import LocalDatabase from "./local_database.mjs";
import Model from "./model.mjs";

// Based on Hologram.Component.Derived.QueryCheck
//
// What a derived field's query must not ask for in the browser: an attribute the browser never
// holds. A claim of trust needs no check here - the client's trust/1 already refuses one, since the
// browser has no server authority to claim. Nor does a type no rule lets anyone read, which the
// server refuses on its render: a deploy changing only the rules hands an open tab rules leaving
// such a type none, and that tab answers its query from the rows it holds rather than failing its
// render.
//
// Names are resolved the way Hologram.Query.Stage's predicate_references/1 resolves them: from the
// queried row, through each quantifier's source, an outer name reading the row that many quantifiers
// out.
//
// DB.read asks the same of the query it is handed, on both tiers: here always, on the server while a
// template or a derived function is being evaluated.
//
// It also tells whether the browser can answer a query at all: one reading a type sync never sends
// - one no browser code names - answers from rows that are never kept current.
//
// And it tells which queries only a derived field may read (see lazyRefusal).
//
// WARNING: must match Hologram.Component.Derived.QueryCheck's server_only_refusal/1 and
// lazy_refusal/1 and, for unsyncedRefusal, validate_synced_types!/3 in Hologram.Template.Renderer,
// messages included.
export default class QueryCheck {
  // Based on Hologram.Entity.Derived.stated_field?/2
  //
  // Whether the given name is a derived field of the given type holding a value that the server states,
  // rather than one computed from the held rows: a value computed from a set - a to-many, an inverse or
  // a quantifier's source - with a lazy type at its end or further along what is read through it, in the
  // field's own definition or in one of a derived field it reads. The held rows can't tell a complete
  // set of a lazy type from part of one.
  //
  // WARNING: must match Hologram.Entity.Derived.stated_field?/2, or a value the server states isn't read.
  static isStatedField(type, name) {
    return (
      LocalDatabase.hasLazyTypes() &&
      Model.isEntityType(type) &&
      Model.derivedField(type, name)?.kind === "scalar" &&
      QueryCheck.#derivedReadsLazySet({inSet: false, type}, name, [])
    );
  }

  // Why browser code can't read the given normalized query term outside a derived field, as the rest
  // of a sentence about it, or null when it can: it reads a lazy type, whose rows the browser holds
  // only as its derived fields loaded them.
  static lazyRefusal(term) {
    const lazyTypes = QueryCheck.#lazyTypes(term);

    if (lazyTypes.length === 0) {
      return null;
    }

    return `reads ${lazyTypes.sort().join(", ")} (sync_mode: :lazy), and the browser holds only the rows its derived fields loaded. For the rows on screen, read the field loading them, like component.derived.products. To show other rows, set the state a field's query reads, so that the field loads them. For anything else, read them in a command.`;
  }

  // Whether the given normalized query term reads a lazy type.
  static readsLazyType(term) {
    return QueryCheck.#lazyTypes(term).length > 0;
  }

  // Why the given normalized query term can't be a derived field's query or one DB.read answers, as
  // the rest of a sentence about it, or null when it can.
  static refusal(term) {
    return QueryCheck.#serverOnlyRefusal(term);
  }

  // Why the browser can't answer the given normalized query term, as the rest of a sentence about
  // it, or null when it can: the term reads a type the bundle lists among the ones sync sends no
  // rows of (Hologram.sync.syncedTypes). A bundle without the list, like one built before it,
  // checks nothing. A type the bundle's model doesn't hold, which a name built at run time can
  // reach, is told as unsynced rather than walked.
  static unsyncedRefusal(term) {
    const synced = globalThis.Hologram.sync?.syncedTypes;

    if (!Array.isArray(synced)) {
      return null;
    }

    const syncedSet = new Set(synced);

    const unsynced = QueryCheck.readTypes(term)
      .filter((type) => !syncedSet.has(type))
      .sort();

    if (unsynced.length === 0) {
      return null;
    }

    const rows = unsynced.length === 1 ? "its rows" : "their rows";

    return `reads ${unsynced.join(", ")}, which browser code never names, so sync never sends ${rows} - name the entity type, or the relationship or derived field leading to it, as written in browser code, like include(project) or %Project{}`;
  }

  // Based on Hologram.Sync.Window.entity_types/1
  //
  // The entity types the given normalized query term reads: its own, the ones its paths,
  // quantifiers, derived fields and includes reach, each once. The walk unsyncedRefusal checks.
  static readTypes(term) {
    return Model.isEntityType(term.entity)
      ? [...new Set(QueryCheck.#readTypes(term, QueryCheck.#newWalk()))]
      : [term.entity];
  }

  // The entity types the includes of the given normalized query term read, each once - the rows
  // a row of its answer embeds.
  static includeTypes(term) {
    if (!Model.isEntityType(term.entity)) {
      return [];
    }

    const walk = QueryCheck.#newWalk();

    const derivedTypes = Object.keys(term.include).flatMap((name) =>
      QueryCheck.#derivedTypes(term.entity, name, walk),
    );

    const subTermTypes = QueryCheck.#subTerms(term).flatMap((subTerm) =>
      QueryCheck.#readTypes(subTerm, walk),
    );

    return [...new Set([...derivedTypes, ...subTermTypes])];
  }

  // The entity types the filter of the given derived field's query reaches through rows other than the
  // ones it filters, each once: along its paths and its quantifiers' sources, and in what the derived
  // fields it reads are computed from. The rows those fields only embed for display don't count, since
  // they can't change a match. The type of the filtered rows is among them only when one of those
  // leads back to it.
  static filterTypes(term) {
    const types = QueryCheck.#reachedTypes(
      term.filter,
      [term.entity, term.source.owner],
      QueryCheck.#newWalk({countsEmbedded: false}),
    );

    return [...new Set(types)];
  }

  // Based on the chains Hologram.Query.Stage's relationship_chains/1 lists: the relationships each
  // path and each quantifier's source follows from the queried row.
  static #chains(clauses, prefixes) {
    return clauses.flatMap((clause) => {
      if (Array.isArray(clause)) {
        const [name, _operator, operand] = clause;

        return [name, QueryCheck.#operandName(operand)]
          .filter((each) => each !== null)
          .map((each) => QueryCheck.#resolvedName(each, prefixes))
          .filter((path) => Array.isArray(path) && path.length >= 2)
          .map((path) => path.slice(0, -1));
      }

      if (Object.hasOwn(clause, "or")) {
        return clause.or.flatMap((alternative) =>
          QueryCheck.#chains(alternative, prefixes),
        );
      }

      const chain = QueryCheck.#sourceChain(clause.source, prefixes);

      return [
        chain,
        ...QueryCheck.#chains(clause.filter, [chain, ...prefixes]),
      ];
    });
  }

  // Whether the clauses read a set of a lazy type (see isStatedField) from the first of the given rows,
  // the others being the rows above it, nearest first. A row is given by its type and whether a set led
  // to it.
  static #clausesReadLazySet(clauses, rows, walked) {
    return clauses.some((clause) => {
      if (Array.isArray(clause)) {
        const [name, _operator, operand] = clause;

        return [name, QueryCheck.#operandName(operand)]
          .filter((each) => each !== null)
          .some((each) => {
            const {path, row} = QueryCheck.#startOf(each, rows);

            return QueryCheck.#nameReadsLazySet(path, row, walked);
          });
      }

      if (Object.hasOwn(clause, "or")) {
        return clause.or.some((alternative) =>
          QueryCheck.#clausesReadLazySet(alternative, rows, walked),
        );
      }

      const {path, row} = QueryCheck.#startOf(clause.source, rows);
      const source = QueryCheck.#followed(path, row, walked);

      return (
        source.readsLazySet ||
        QueryCheck.#clausesReadLazySet(
          clause.filter,
          [source.row, ...rows],
          walked,
        )
      );
    });
  }

  // Whether a derived field's definition reads a set of a lazy type from the row it is computed for.
  static #definitionReadsLazySet(definition, row, walked) {
    if ("query" in definition) {
      const {filter, sort, source} = definition.query;
      const set = QueryCheck.#followed(source.chain, row, walked);

      return (
        set.readsLazySet ||
        QueryCheck.#clausesReadLazySet(filter, [set.row, row], walked) ||
        sort.some(([name]) =>
          QueryCheck.#nameReadsLazySet([name], set.row, walked),
        )
      );
    }

    if ("if" in definition) {
      return (
        QueryCheck.#clausesReadLazySet(definition.if, [row], walked) ||
        QueryCheck.#definitionReadsLazySet(definition.then, row, walked) ||
        QueryCheck.#definitionReadsLazySet(definition.else, row, walked)
      );
    }

    if ("concat" in definition) {
      return definition.concat.some((operand) =>
        QueryCheck.#definitionReadsLazySet(operand, row, walked),
      );
    }

    if ("condition" in definition) {
      return QueryCheck.#clausesReadLazySet(
        definition.condition,
        [row],
        walked,
      );
    }

    return (
      "name" in definition &&
      QueryCheck.#nameReadsLazySet([definition.name].flat(), row, walked)
    );
  }

  // The types a derived field's definition reads, from the row of the given type it is computed for:
  // its queries' types and the rows along their sources, and what the names, conditions and
  // branches it is built from read on that row.
  static #definitionTypes(definition, ownerType, walk) {
    // A definition's query is about the rows its source leads to from the row it is computed for,
    // and names that row one quantifier out, as Hologram.Query.Window reads it. Every definition's
    // query has a source (Hologram.Entity.Derived.lower/1).
    if ("query" in definition) {
      const term = definition.query;
      const {chain, owner} = term.source;

      return [
        ...QueryCheck.#hopTypes(owner, chain, walk),
        ...QueryCheck.#readTypesFrom(
          walk.countsEmbedded ? term : {...term, include: {}},
          owner,
          [chain, []],
          walk,
        ),
      ];
    }

    if ("if" in definition) {
      return [
        ...QueryCheck.#rowClauseTypes(definition.if, ownerType, walk),
        ...QueryCheck.#definitionTypes(definition.then, ownerType, walk),
        ...QueryCheck.#definitionTypes(definition.else, ownerType, walk),
      ];
    }

    if ("concat" in definition) {
      return definition.concat.flatMap((operand) =>
        QueryCheck.#definitionTypes(operand, ownerType, walk),
      );
    }

    if ("condition" in definition) {
      return QueryCheck.#rowClauseTypes(definition.condition, ownerType, walk);
    }

    if ("name" in definition) {
      const path = Array.isArray(definition.name)
        ? definition.name
        : [definition.name];

      const hops = path.slice(0, -1);
      const target = QueryCheck.#pathTarget(ownerType, hops);

      return [
        ...QueryCheck.#hopTypes(ownerType, hops, walk),
        ...QueryCheck.#derivedTypes(target, path[path.length - 1], walk),
      ];
    }

    return [];
  }

  // Whether the definition of the named derived field of the given row reads a set of a lazy type. A
  // field reached again inside its own reads adds nothing.
  static #derivedReadsLazySet(row, name, walked) {
    const key = `${row.type}/${name}`;
    const {definition} = Model.derivedField(row.type, name);

    return (
      !walked.includes(key) &&
      !!definition &&
      QueryCheck.#definitionReadsLazySet(definition, row, [key, ...walked])
    );
  }

  // What reading the named derived field of the given type reads: the rows it holds and what its
  // definition reads. Each field is walked once, so fields reading each other end.
  static #derivedTypes(type, name, walk) {
    const key = `${type}/${name}`;

    if (!Model.isEntityType(type) || walk.seen.has(key)) {
      return [];
    }

    const derived = Model.derivedField(type, name);

    if (derived === null) {
      return [];
    }

    walk.seen.add(key);

    const rowTypes = derived.kind === "scalar" ? [] : [derived.entity];

    const definitionTypes = derived.definition
      ? QueryCheck.#definitionTypes(derived.definition, type, walk)
      : [];

    return [...rowTypes, ...definitionTypes];
  }

  // The row the given chain leads to from the given one, or null when the model doesn't tell, and whether
  // a set of a lazy type is read on the way. Every inverse counts as a set, one holding a single row
  // too, since its row is found among the rows of its type the way a set's are. So does a derived field
  // holding rows, since its queries read sets.
  static #followed(chain, row, walked) {
    let current = row;

    for (const name of chain) {
      if (current === null || !Model.isEntityType(current.type)) {
        return {readsLazySet: false, row: null};
      }

      const derived = Model.derivedField(current.type, name);

      if (
        derived !== null &&
        QueryCheck.#derivedReadsLazySet(current, name, walked)
      ) {
        return {readsLazySet: true, row: null};
      }

      const inverse = Model.own(Model.inverses(current.type), name);

      const relationship =
        inverse ?? Model.own(Model.relationships(current.type), name);

      const type = derived?.entity ?? relationship?.type;

      if (type === undefined) {
        return {readsLazySet: false, row: null};
      }

      const inSet =
        current.inSet ||
        derived !== null ||
        inverse !== undefined ||
        relationship.toMany;

      if (inSet && LocalDatabase.isLazyType(type)) {
        return {readsLazySet: true, row: null};
      }

      current = {inSet, type};
    }

    return {readsLazySet: false, row: current};
  }

  // The types each relationship of the given chain leads to from the given type, and what a derived
  // field among them reads.
  static #hopTypes(type, chain, walk) {
    const types = [];

    // A type the bundle's model doesn't hold leads nowhere it can tell.
    chain.reduce((current, name) => {
      if (current === null || !Model.isEntityType(current)) {
        return null;
      }

      types.push(...QueryCheck.#derivedTypes(current, name, walk));

      const next = QueryCheck.#relatedType(current, name);
      types.push(next);

      return next;
    }, type);

    return types;
  }

  static #joinedName(prefix, name) {
    if (prefix.length === 0) {
      return name;
    }

    return [...prefix, ...(Array.isArray(name) ? name : [name])];
  }

  static #lazyTypes(term) {
    if (!LocalDatabase.hasLazyTypes()) {
      return [];
    }

    return QueryCheck.readTypes(term).filter((type) =>
      LocalDatabase.isLazyType(type),
    );
  }

  // Whether reading the name the given path ends with reads a set of a lazy type: on the way to the row
  // it is read on, or in the definition of the derived field it names.
  static #nameReadsLazySet(path, row, walked) {
    const name = path[path.length - 1];
    const end = QueryCheck.#followed(path.slice(0, -1), row, walked);

    return (
      end.readsLazySet ||
      (end.row !== null &&
        Model.isEntityType(end.row.type) &&
        Model.derivedField(end.row.type, name)?.kind === "scalar" &&
        QueryCheck.#derivedReadsLazySet(end.row, name, walked))
    );
  }

  // What one walk of the types a query reads keeps: the derived fields it went through, and whether
  // the rows their definitions embed count.
  static #newWalk({countsEmbedded = true} = {}) {
    return {countsEmbedded, seen: new Set()};
  }

  static #operandName(operand) {
    return operand !== null &&
      typeof operand === "object" &&
      !Array.isArray(operand) &&
      Object.hasOwn(operand, "attribute")
      ? operand.attribute
      : null;
  }

  static #pathTarget(type, relationshipNames) {
    return relationshipNames.reduce(
      (current, name) =>
        current !== null && Model.isEntityType(current)
          ? QueryCheck.#relatedType(current, name)
          : null,
      type,
    );
  }

  // The types the given normalized term reads - its own, the ones its paths and quantifiers' sets go
  // through, the ones the derived fields it reads, sorts on or includes are computed from, and the
  // ones of the terms it includes - as Hologram.Query.Window.entity_types/1 lists them.
  static #readTypes(term, walk) {
    return QueryCheck.#readTypesFrom(term, term.entity, [[]], walk);
  }

  // The same, with the term's names resolved from the given root through the given prefixes, as
  // #references resolves them: the relationships to the term's rows from the root, then to each row
  // above them.
  static #readTypesFrom(term, root, prefixes, walk) {
    const hopTypes = QueryCheck.#chains(term.filter, prefixes).flatMap(
      (chain) => QueryCheck.#hopTypes(root, chain, walk),
    );

    const derivedTypes = [
      ...QueryCheck.#references(term.filter, prefixes).map(({chain, name}) => [
        QueryCheck.#pathTarget(root, chain),
        name,
      ]),
      ...term.sort.map(([name, _direction]) => [term.entity, name]),
      ...Object.keys(term.include).map((name) => [term.entity, name]),
    ].flatMap(([type, name]) => QueryCheck.#derivedTypes(type, name, walk));

    return [
      term.entity,
      ...hopTypes,
      ...derivedTypes,
      ...QueryCheck.#subTerms(term).flatMap((subTerm) =>
        QueryCheck.#readTypes(subTerm, walk),
      ),
    ];
  }

  // The types the clauses reach from a row of the first given type, the others being the types of the
  // rows above it, nearest first.
  static #reachedTypes(clauses, rowTypes, walk) {
    return clauses.flatMap((clause) => {
      if (Array.isArray(clause)) {
        const [name, _operator, operand] = clause;

        return [name, QueryCheck.#operandName(operand)]
          .filter((each) => each !== null)
          .flatMap((each) => {
            const {path, row: type} = QueryCheck.#startOf(each, rowTypes);
            const hops = path.slice(0, -1);

            return [
              ...QueryCheck.#hopTypes(type, hops, walk),
              ...QueryCheck.#derivedTypes(
                QueryCheck.#pathTarget(type, hops),
                path[path.length - 1],
                walk,
              ),
            ];
          });
      }

      if (Object.hasOwn(clause, "or")) {
        return clause.or.flatMap((alternative) =>
          QueryCheck.#reachedTypes(alternative, rowTypes, walk),
        );
      }

      const {path, row: type} = QueryCheck.#startOf(clause.source, rowTypes);
      const relatedType = QueryCheck.#pathTarget(type, path);

      return [
        ...QueryCheck.#hopTypes(type, path, walk),
        ...QueryCheck.#reachedTypes(
          clause.filter,
          [relatedType, ...rowTypes],
          walk,
        ),
      ];
    });
  }

  // The names the clauses read, each as the relationships from the queried row to the row it is an
  // attribute of, and its own name.
  static #references(clauses, prefixes) {
    return clauses.flatMap((clause) => {
      if (Array.isArray(clause)) {
        const [name, _operator, operand] = clause;

        return [name, QueryCheck.#operandName(operand)]
          .filter((each) => each !== null)
          .map((each) =>
            QueryCheck.#reference(QueryCheck.#resolvedName(each, prefixes)),
          );
      }

      if (Object.hasOwn(clause, "or")) {
        return clause.or.flatMap((alternative) =>
          QueryCheck.#references(alternative, prefixes),
        );
      }

      const chain = QueryCheck.#sourceChain(clause.source, prefixes);

      return QueryCheck.#references(clause.filter, [chain, ...prefixes]);
    });
  }

  static #reference(name) {
    return Array.isArray(name)
      ? {chain: name.slice(0, -1), name: name[name.length - 1]}
      : {chain: [], name};
  }

  // What clauses read from a row of the given type, like a derived field's condition. The row itself
  // isn't counted: whatever led to it was.
  static #rowClauseTypes(clauses, type, walk) {
    const [_rowType, ...types] = QueryCheck.#readTypes(
      {entity: type, filter: clauses, include: {}, sort: []},
      walk,
    );

    return types;
  }

  // The type of the rows a relationship or a derived field holding rows leads to.
  static #relatedType(type, name) {
    const derived = Model.derivedField(type, name);

    return derived ? derived.entity : Model.pathTarget(type, [name]);
  }

  static #resolvedName(name, prefixes) {
    if (name !== null && typeof name === "object" && !Array.isArray(name)) {
      return QueryCheck.#joinedName(prefixes[name.outer], name.name);
    }

    return QueryCheck.#joinedName(prefixes[0], name);
  }

  static #serverOnlyReferences(term) {
    const references = [
      ...QueryCheck.#references(term.filter, [[]]).map(({chain, name}) => ({
        name,
        type: QueryCheck.#pathTarget(term.entity, chain),
      })),
      ...term.sort.map(([name, _direction]) => ({name, type: term.entity})),
    ].filter(
      ({name, type}) => type !== null && Model.entry(type).serverOnly.has(name),
    );

    const namesByType = new Map();

    for (const {name, type} of references) {
      if (!namesByType.has(type)) {
        namesByType.set(type, []);
      }

      namesByType.get(type).push(name);
    }

    const own = namesByType.has(term.entity)
      ? [[term.entity, namesByType.get(term.entity)]]
      : [];

    const paths = [...namesByType.entries()]
      .filter(([type, _names]) => type !== term.entity)
      .sort(([left], [right]) => (left < right ? -1 : left > right ? 1 : 0));

    return [
      ...[...own, ...paths].map(([type, names]) => [
        type,
        [...new Set(names)].sort(),
      ]),
      ...QueryCheck.#subTerms(term).flatMap((subTerm) =>
        QueryCheck.#serverOnlyReferences(subTerm),
      ),
    ];
  }

  static #serverOnlyRefusal(term) {
    const references = QueryCheck.#serverOnlyReferences(term);

    if (references.length === 0) {
      return null;
    }

    const listing = references
      .map(
        ([type, names]) =>
          `${type} ${names.map((name) => `:${name}`).join(", ")}`,
      )
      .join(", ");

    return `filters or sorts on server_only attributes (${listing}) - the client never holds those values, so it could not evaluate the reference locally. Drop the reference, or read the rows in init/3 or a command, through the trusted backend API.`;
  }

  static #sourceChain(source, prefixes) {
    if (Array.isArray(source)) {
      return [...prefixes[0], ...source];
    }

    return [...prefixes[source.outer], ...source.name];
  }

  // The names a clause's name or source is written with, as a path, and the one of the given rows it is
  // read on, the filtered row first and the ones above it after, nearest first.
  static #startOf(name, rows) {
    return name !== null && typeof name === "object" && !Array.isArray(name)
      ? {path: [name.name].flat(), row: rows[name.outer]}
      : {path: [name].flat(), row: rows[0]};
  }

  // The terms a term includes, in name order. A derived field holding a value is included with
  // nothing under it.
  static #subTerms(term) {
    return Object.keys(term.include)
      .sort()
      .map((name) => term.include[name])
      .filter((subTerm) => subTerm !== null);
  }
}
