# Recordings of released versions

Each file here holds the real messages a tab of one released version of Hologram has for the server. `test/released_messages_test.exs` replays every file against the current code, so a change that stops the server or the new bundle from reading what a released version left behind fails a test.

A browser can send a write long after the bundle that made it was replaced, so every release with the data layer has a file, from v0.13.0 on.

## What a file holds

- `release`: the Hologram version that made it
- `history`: the version, data model digest, time and Hologram version of each migration the release had applied
- `databases`: the browser's IndexedDB databases, with two batches of writes in the queue
- `cookies`: the browser's cookies
- `requests`: the two write requests, the handshake and the stream request the tab sent

The tokens and cookies are signed with this test app's own key, which is in `config/test.exs`, so they give access to nothing real.

## Recording a release

A release is recorded after its tag is out, since the recording is made from the tag's own code. From `test/cluster`, run:

```
git fetch --tags
./record_releases.sh
```

It records every release that has no file yet. It needs PostgreSQL, Chrome and ChromeDriver, as the cluster tests do, and the network. Then run `mix test test/released_messages_test.exs` and commit the new file.

`./record_releases.sh <tag>` records one release again and overwrites its file. That's only for a file that isn't committed yet, like after a fix to the recorder.

## Rules

Never edit or delete a committed file. The digests, the tokens and the shapes in it are what real browsers hold, and one made over with the current code would hide the very breaks the replays are for.

A new migration of this app needs a later version than every existing one, or the recorded histories are no longer the start of the app's own.

A merge can break that too, like when `master` ships a recording with a migration later than one that is only on `dev`. A migration that no recording holds yet can still get a later version, so renumber that one, never the recording.

## When a replay fails

Fix the change, so that the old shape is still read.

When the shape has to break, change what the test expects of the releases it breaks, in the same PR, and say so in the PR and in the release notes: their users can lose the writes they have queued.
