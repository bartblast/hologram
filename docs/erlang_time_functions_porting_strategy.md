# Erlang Time Functions Porting Strategy

This strategy is based on the official [Erlang Time and Time Correction documentation](https://www.erlang.org/doc/apps/erts/time_correction).

## Background

Erlang's time system is built on this core relationship:

```
Erlang System Time = Erlang Monotonic Time + Time Offset
```

In Erlang, this formula is fundamental because Erlang System Time and OS System Time can differ due to Erlang's time correction mechanisms. However, in our JavaScript implementation, we don't have time correction - both `:erlang.system_time/0` and `:os.system_time/0` map directly to `Date.now()`. Since OS system time and Erlang system time are identical in our environment, all functions that need system time (`:erlang.system_time/0`, `:erlang.system_time/1`, `:erlang.time_offset/0`) use `:os.system_time` directly rather than going through `:erlang.system_time`. The formula still holds, within a small limit: `time_offset` is derived as `os.system_time - monotonic_time`.

On the BEAM the offset stays the same from call to call. In the `no_time_warp` mode it never changes, and in `multi_time_warp`, the default since OTP 26, it changes only now and then, when the BEAM brings it back in line with the OS clock. The difference between the two JavaScript clocks changes on nearly every call: they are read one after the other, and `Date.now()` moves in whole milliseconds. So `:erlang.time_offset/0` keeps the offset it gave in `ERTS.keptTimeOffset` and gives it again, until the difference is more than 10 ms away from it, like after sleep or when the OS clock was set. Then it keeps and gives the new difference. The system time still comes straight from the OS clock, so it can differ from `monotonic_time + time_offset` by up to those 10 ms.

## Architecture

### Layer 1: Base Functions (JS API abstraction)

These are the **only** functions that should read the JavaScript clocks:

| Function | JS API | Notes |
|----------|--------|-------|
| `:os.system_time/0` | `Date.now()` | Convert to nanoseconds |
| `:erlang.monotonic_time/0` | `performance.now()` | Read through `ERTS.monotonicTime()`, which adds `ERTS.clockOffset` and never gives less than `ERTS.clockFloor`, convert to nanoseconds |

`performance.now()` counts from the start of its own page or worker, so in a worker it's behind the page's. `ERTS.clockOffset` is the difference in milliseconds, which makes both give the same monotonic time. In a page it's 0. A worker works it out when it starts, as the difference between its own `Date.now() - performance.now()` and the page's. Once its scripts are loaded, it replaces that with the difference between the page's `performance.now()` in the `connect` message and its own, since the OS clock can have changed in the meantime. This leaves the worker behind the page by the time the message took, or ahead by less than one step of the browser's rounding. Later messages from the page carry its `performance.now()` too, and move the offset up when they show that the worker is behind. The two `performance.timeOrigin` values wouldn't do: browsers set them from the OS clock once, so they disagree after a sleep or a change of the OS clock.

Monotonic time must not go back from a message's sender to its receiver, so the `connect` message and everything sent over the channels between the page and the workers (see `erts/threads.mjs`) carry the sender's monotonic time. The answers of `WorkerPool.call()` don't go over a channel and carry none. The highest one that arrived is `ERTS.clockFloor`, and the receiver's monotonic time stands still there until its own clock has caught up. The receiver doesn't move its clock up instead: browsers round `performance.now()`, at different moments in each thread, so two threads that exchange many messages would drive each other's clocks ahead of the real time without end. Relative timers and `receive` timeouts go by the thread's own clock, so the monotonic time measured across one can be too short by as long as it stood still.

All other functions should delegate to these rather than calling JS APIs directly. The exceptions are the time zone conversions in `:erlang.universaltime_to_localtime/1` and `:erlang.localtime_to_universaltime/2`, which use `Date` for its local time support, but never read the clock, and the timer functions like `:erlang.send_after/3`, which read `performance.now()` because the scheduler keeps its deadlines on that clock. The start of a web worker reads both clocks too, in `WorkerPool.startSlot()` on the page and in `WorkerRuntime` in the worker, to work out `ERTS.clockOffset`. `Threads.times()` and `Threads.catchUp()` read `performance.now()` to keep that offset right. An absolute time given to a timer function is Erlang monotonic time, so `ERTS.clockOffset` is subtracted from it to get the deadline. In a build with the worker pool, such a timer can be late by the time that `ERTS.clockFloor` is ahead, or by what the offset goes up after the timer was set, but it's never early.

### Layer 2: Utility

| Function | Implementation |
|----------|----------------|
| `:erlang.convert_time_unit/3` | Not ported: compiled from its Erlang source, pure math conversion between time units |
| `:erlang._convert_native_time/2` | Private helper, pure math conversion from native time to the given unit, rounds down and expects a unit already checked with `:erlang._is_valid_time_unit/1` |
| `:erlang.universaltime_to_posixtime/1` | Pure calendar math (ERTS `gregday`), validates the datetime with `:erlang._parse_datetime/2` |
| `:erlang.posixtime_to_universaltime/1` | Pure calendar math (ERTS `seconds_to_univ`), takes a signed 64-bit integer |
| `:erlang.universaltime_to_localtime/1` | Local getters of a `Date` built from the UTC datetime, validates the datetime with `:erlang._parse_datetime/2`, moves years from 10000 up into 9600..9999 by a multiple of 400 because `Date` stops at year 275760 |
| `:erlang.localtime_to_universaltime/2` | Local `Date` constructor, with a `true` or `false` DST flag takes the offset of the nearest instant with that DST state, searched like in `mktime` from glibc 2.37+, and ignores the flag if there is none within about 7 years 3 months, validates the datetime with `:erlang._parse_datetime/2`, moves far years the same way |

Supported units: `second`, `millisecond`, `microsecond`, `nanosecond`, `native`

**Note:** `native` unit = nanoseconds for API compatibility with Erlang. However, `performance.now()` actual precision is ~100 microseconds to 1 millisecond (due to browser timing attack mitigations), so values will have nanosecond granularity but not nanosecond accuracy.

### Layer 3: Derived Erlang functions

| Function | Implementation |
|----------|----------------|
| `:erlang.time_offset/0` | `os.system_time() - erlang.monotonic_time()`, kept in `ERTS.keptTimeOffset` until the difference moves by more than 10 ms (uses OS time directly, see Background) |
| `:erlang.system_time/0` | Delegate to `:os.system_time/0` (see Background) |
| `:erlang.universaltime/0` | `posixtime_to_universaltime(os.system_time() div 1_000_000_000)` |
| `:erlang.timestamp/0` | `{us div 10^12, (us div 10^6) rem 10^6, us rem 10^6}` where `us = os.system_time() div 1000` |
| `:erlang.now/0` | Split like in `timestamp()`, with `us` = the last value + 1 when `os.system_time() div 1000` isn't above the last value, which `ERTS.lastNowMicroseconds` keeps for the whole page load. With the worker pool on, `us` is rounded to a multiple of 256 plus the thread's slot |
| `:erlang.localtime/0` | `universaltime_to_localtime(universaltime())` |
| `:erlang.date/0` | The date element of `localtime()` |
| `:erlang.time/0` | The time element of `localtime()` |
| `:erlang.localtime_to_universaltime/1` | Not ported: compiled from its Erlang source, `localtime_to_universaltime(localtime, :undefined)` |
| `:os.perf_counter/0` | Delegate to `:erlang.monotonic_time/0` (the `perf_counter` unit is nanoseconds) |
| `:os.timestamp/0` | Split `:os.system_time/0` into `{MegaSecs, Secs, MicroSecs}` |

### Layer 4: Unit variants

Most `/1` variants delegate to their `/0` counterpart + `:erlang._convert_native_time/2`, a private helper that turns a native time into the given unit, rounding down like `convert_time_unit/3`:

| Function | Implementation |
|----------|----------------|
| `:os.system_time/1` | `_convert_native_time(os.system_time(), unit)` |
| `:erlang.monotonic_time/1` | `_convert_native_time(erlang.monotonic_time(), unit)` |
| `:erlang.system_time/1` | Delegate to `:os.system_time/1` (same rationale as `/0` variant) |
| `:erlang.time_offset/1` | `_convert_native_time(erlang.time_offset(), unit)` |

## Dependency Graph

```
Layer 1 (Base functions):
    Date.now()  ─────────────►  :os.system_time/0
    ERTS.monotonicTime()  ──►  :erlang.monotonic_time/0

Layer 2 (Utility):
    :erlang.convert_time_unit/3  (compiled, not ported, pure math)
    :erlang._convert_native_time/2  (no dependencies, pure math)
    :erlang._parse_datetime/2  ──►  :erlang.universaltime_to_posixtime/1  (pure math)
    :erlang.posixtime_to_universaltime/1  (no dependencies, pure math)
    :erlang._parse_datetime/2  ──►  :erlang.universaltime_to_localtime/1  (local time zone)
    :erlang._parse_datetime/2  ──►  :erlang.localtime_to_universaltime/2  (local time zone)

Layer 3 (Derived):
    :os.system_time/0  ──────►  :erlang.system_time/0
    :os.system_time/0  ──────►  :os.timestamp/0
    :erlang.monotonic_time/0  ──►  :os.perf_counter/0

    :os.system_time/0
            +                ──►  :erlang.time_offset/0
    :erlang.monotonic_time/0

    :os.system_time/0
            +                          ──►  :erlang.universaltime/0
    :erlang.posixtime_to_universaltime/1

    :os.system_time/0  ──────►  :erlang.timestamp/0
    :os.system_time/0  ──────►  :erlang.now/0

    :erlang.universaltime/0
            +                          ──►  :erlang.localtime/0
    :erlang.universaltime_to_localtime/1

    :erlang.localtime/0  ────►  :erlang.date/0
    :erlang.localtime/0  ────►  :erlang.time/0

    :erlang.localtime_to_universaltime/2  ──►  :erlang.localtime_to_universaltime/1  (compiled, not ported)

Layer 4 (Unit variants):
    :foo/0 + :erlang._convert_native_time/2  ──►  :foo/1
    :os.system_time/1  ──────────────────────►  :erlang.system_time/1
```

## Implementation Order

If you're implementing multiple functions, this order respects dependencies:

1. `:os.system_time/0`
2. `:erlang.monotonic_time/0`
3. `:erlang.time_offset/0`
4. `:erlang.system_time/0`
5. `:erlang._convert_native_time/2`
6. All `/1` variants
7. `:erlang.universaltime_to_posixtime/1`
8. `:erlang.posixtime_to_universaltime/1`
9. `:erlang.universaltime/0`
10. `:erlang.timestamp/0`
11. `:erlang.now/0`
12. `:erlang.universaltime_to_localtime/1`
13. `:erlang.localtime/0`
14. `:erlang.date/0`
15. `:erlang.time/0`
16. `:erlang.localtime_to_universaltime/2`

`:erlang.convert_time_unit/3` and `:erlang.localtime_to_universaltime/1` aren't on the list, since they are compiled from their Erlang source.

## Why This Strategy?

1. **Single abstraction point**: Apart from the exceptions listed under Layer 1, only the two base functions read the JS clocks, so any future change to how the clocks are read only requires updating these two functions. The time zone conversions `:erlang.universaltime_to_localtime/1` and `:erlang.localtime_to_universaltime/2` use `Date` too, but without reading the clock. The timers, in the ports and in the scheduler, read `performance.now()` themselves, so a change to the monotonic clock has to cover them too, like `ERTS.clockOffset` does for absolute times.
2. **Mirrors Erlang's design**: Base functions provide raw values, derived functions build on top.
3. **Consistency**: All `/1` variants work the same way (delegate to `/0` + convert).
4. **Testability**: Derived functions can be tested by verifying they correctly delegate to the base functions.
