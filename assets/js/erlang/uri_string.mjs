"use strict";

import Bitstring from "../bitstring.mjs";
import Erlang_Unicode from "../erlang/unicode.mjs";
import Interpreter from "../interpreter.mjs";
import Type from "../type.mjs";

// IMPORTANT!
// If the given ported Erlang function calls other Erlang functions, then list such dependencies in the "Deps" comment (see :erlang./=/2 for an example).
// Also, in such case add respective call graph edges in Hologram.CallGraph.list_runtime_mfas/1.

const Erlang_Uri_String = {
  // Start parse/1
  "parse/1": (uriString) => {
    // Helpers

    // Collects parsed pieces into a map.
    const buildResultMap = (uri) => {
      const pairs = [];

      if (uri.scheme !== undefined) {
        pairs.push([Type.atom("scheme"), Type.bitstring(uri.scheme)]);
      }

      if (uri.userinfo !== undefined) {
        pairs.push([Type.atom("userinfo"), Type.bitstring(uri.userinfo)]);
      }

      if (uri.host !== undefined) {
        pairs.push([Type.atom("host"), Type.bitstring(uri.host)]);
      }

      if (uri.port !== undefined) {
        const portValue =
          uri.port === null ? Type.atom("undefined") : Type.integer(uri.port);

        pairs.push([Type.atom("port"), portValue]);
      }

      if (uri.path !== undefined) {
        pairs.push([Type.atom("path"), Type.bitstring(uri.path)]);
      }

      if (uri.query !== undefined) {
        pairs.push([Type.atom("query"), Type.bitstring(uri.query)]);
      }

      if (uri.fragment !== undefined) {
        pairs.push([Type.atom("fragment"), Type.bitstring(uri.fragment)]);
      }

      return Type.map(pairs);
    };

    // For list input, re-encode any binaries in the result back into charlists.
    const convertBinaryFieldsToLists = (result) => {
      if (!Type.isMap(result)) return result;

      const listResult = [];

      for (const encodedKey of Object.keys(result.data)) {
        const [key, value] = result.data[encodedKey];

        if (Type.isBinary(value)) {
          Bitstring.maybeSetTextFromBytes(value);
          listResult.push([key, Type.charlist(value.text)]);
        } else {
          listResult.push([key, value]);
        }
      }

      return Type.map(listResult);
    };

    // The server converts chardata with unicode:characters_to_binary/1 and hands
    // whatever that answers to the parser as it stands, so a badarg reports that
    // identity and anything other than a binary lands in parse_scheme_start/2.
    const decodeListToString = (list) => {
      const result = Erlang_Unicode["characters_to_binary/1"](list);

      if (!Type.isBinary(result)) {
        Interpreter.raiseFunctionClauseError(
          "uri_string",
          "parse_scheme_start",
          2,
          [result, Type.map()],
        );
      }

      Bitstring.maybeSetTextFromBytes(result);

      return result.text;
    };

    // Ensures a binary is valid UTF-8; otherwise raises FunctionClauseError.
    const ensureUtf8Binary = (binary) => {
      Bitstring.maybeSetTextFromBytes(binary);

      if (binary.text === false) {
        Interpreter.raiseFunctionClauseError(
          "uri_string",
          "parse_scheme_start",
          2,
          [binary, Type.map()],
        );
      }

      return binary.text;
    };

    const hasSecondFragmentSeparator = (text) => {
      const index = text.indexOf("#");
      return index !== -1 && text.includes("#", index + 1);
    };

    const isError = (value) => Type.isTuple(value);

    // OTP's payload is what the parser stopped at: a charlist with the
    // offending character, or a binary for an unclosed IPv6 host (empty)
    // or a port longer than 5 characters (its digits).
    const invalidUriError = (payload) =>
      Type.tuple([Type.atom("error"), Type.atom("invalid_uri"), payload]);

    const invalidUriCharError = (char) =>
      invalidUriError(Type.list([Type.integer(char.codePointAt(0))]));

    // Parses the authority portion (//userinfo@host:port).
    const parseAuthority = (state) => {
      if (!state.remaining.startsWith("//")) return state;

      const withoutSlashes = state.remaining.slice(2);
      const atIndex = withoutSlashes.indexOf("@");
      const slashIndex = withoutSlashes.search(/[/?#]/);

      const hasUserinfo =
        atIndex !== -1 && (slashIndex === -1 || atIndex < slashIndex);

      const userinfo = hasUserinfo
        ? withoutSlashes.slice(0, atIndex)
        : undefined;

      const afterUserinfo = hasUserinfo
        ? withoutSlashes.slice(atIndex + 1)
        : withoutSlashes;

      const result = parseHost(state.uri, userinfo, afterUserinfo);

      // When anything after userinfo is invalid, OTP parses the whole authority
      // as a host instead and reports where that fails.
      const isInvalid =
        isError(result) || hasSecondFragmentSeparator(result.remaining);

      return hasUserinfo && isInvalid
        ? parseHost(state.uri, undefined, withoutSlashes)
        : result;
    };

    const parseFragmentPart = (state) => {
      if (!state.remaining.startsWith("#")) return state;

      const fragment = state.remaining.slice(1);

      if (hasSecondFragmentSeparator(state.remaining)) {
        return invalidUriCharError("#");
      }

      return {uri: {...state.uri, fragment}, remaining: ""};
    };

    // Parses host and port, including IPv6 [host] and empty ports.
    const parseHost = (uri, userinfo, text) => {
      if (text.startsWith("[")) {
        // OTP reads IPv6 characters (hex digits, ':' and '.') up to the closing
        // bracket and stops at the first other character.
        const hostLength = text.slice(1).search(/[^0-9a-fA-F:.]/);

        if (hostLength === -1) {
          return invalidUriError(Type.bitstring(""));
        }

        const closeBracketIndex = hostLength + 1;
        const afterIpv6Chars = text.slice(closeBracketIndex);

        if (!afterIpv6Chars.startsWith("]")) {
          return invalidUriCharError(afterIpv6Chars);
        }

        // OTP keeps hex digits after the closing bracket as part of the host,
        // so "[::1]a" gives the host "::1]a".
        const hexSuffix = text
          .slice(closeBracketIndex + 1)
          .match(/^[0-9a-fA-F]*/)[0];

        const host =
          hexSuffix === ""
            ? text.slice(1, closeBracketIndex)
            : text.slice(1, closeBracketIndex + 1 + hexSuffix.length);

        const afterHost = text.slice(closeBracketIndex + 1 + hexSuffix.length);

        // Only a port or the end of the authority can follow the host.
        if (afterHost !== "" && !/^[:/?#]/.test(afterHost)) {
          return invalidUriCharError(afterHost);
        }

        return parsePort(uri, userinfo, host, afterHost);
      }

      const endMatch = text.match(/^([^:/?#]*)(.*)/s);
      const host = endMatch[1];
      const afterHost = endMatch[2];

      // An @ can't be part of a host.
      if (host.includes("@")) {
        return invalidUriCharError("@");
      }

      return parsePort(uri, userinfo, host, afterHost);
    };

    // Path is always present in Erlang's uri_map result.
    const parsePathPart = (state) => {
      const pathEndMatch = state.remaining.match(/^([^?#]*)(.*)/s);
      const path = pathEndMatch[1];

      return {uri: {...state.uri, path}, remaining: pathEndMatch[2]};
    };

    // Adds port if present; empty port string becomes null so it renders as :undefined in the result map.
    const parsePort = (uri, userinfo, host, remaining) => {
      if (!remaining.startsWith(":")) {
        const newUri =
          userinfo === undefined ? {...uri, host} : {...uri, host, userinfo};

        return {uri: newUri, remaining};
      }

      const afterColon = remaining.slice(1);
      const digitMatch = afterColon.match(/^(\d+)/);
      const portStr = digitMatch ? digitMatch[1] : "";

      const portRemainder = digitMatch
        ? afterColon.slice(portStr.length)
        : afterColon;

      const isDelimiterStart =
        portRemainder === "" ||
        portRemainder.startsWith("/") ||
        portRemainder.startsWith("?") ||
        portRemainder.startsWith("#");

      if (!isDelimiterStart) {
        return invalidUriCharError(portRemainder);
      }

      // OTP checks the port length only after the rest of the URI parses.
      if (portStr.length > 5 && !hasSecondFragmentSeparator(portRemainder)) {
        return invalidUriError(Type.bitstring(portStr));
      }

      if (portStr === "") {
        const newUri =
          userinfo === undefined
            ? {...uri, host, port: null}
            : {...uri, host, port: null, userinfo};

        return {uri: newUri, remaining: portRemainder};
      }

      const port = parseInt(portStr, 10);

      const newUri =
        userinfo === undefined
          ? {...uri, host, port}
          : {...uri, host, port, userinfo};

      return {uri: newUri, remaining: portRemainder};
    };

    const parseQueryPart = (state) => {
      if (!state.remaining.startsWith("?")) return state;

      const withoutQuestion = state.remaining.slice(1);
      const queryEndMatch = withoutQuestion.match(/^([^#]*)(.*)/s);
      const query = queryEndMatch[1];

      return {uri: {...state.uri, query}, remaining: queryEndMatch[2]};
    };

    const parseSchemePart = (state) => {
      const schemeMatch = state.remaining.match(
        /^([a-zA-Z][a-zA-Z0-9+\-.]*):(.*)$/s,
      );

      if (!schemeMatch) return state;

      return {
        uri: {...state.uri, scheme: schemeMatch[1]},
        remaining: schemeMatch[2],
      };
    };

    // Runs the parsing pipeline in RFC 3986 order: scheme -> authority -> path -> query -> fragment.
    const parseUri = (text) => {
      const state0 = {uri: {}, remaining: text};

      const state1 = parseSchemePart(state0);
      const state2 = parseAuthority(state1);

      if (isError(state2)) return state2;

      const state3 = parsePathPart(state2);
      const state4 = parseQueryPart(state3);
      const state5 = parseFragmentPart(state4);

      if (isError(state5)) return state5;

      return buildResultMap(state5.uri);
    };

    // Main logic

    if (Type.isBinary(uriString)) {
      const text = ensureUtf8Binary(uriString);
      return parseUri(text);
    }

    if (Type.isList(uriString)) {
      const decoded = decodeListToString(uriString);
      const result = parseUri(decoded);

      return convertBinaryFieldsToLists(result);
    }

    Interpreter.raiseFunctionClauseError("uri_string", "parse", 1, [uriString]);
  },
  // End parse/1
  // Deps: [:unicode.characters_to_binary/1]
};

export default Erlang_Uri_String;
