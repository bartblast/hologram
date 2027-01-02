"use strict";

import CallStack from "./call_stack.mjs";
import ERTS from "../erts.mjs";
import HologramBoxedError from "../errors/boxed_error.mjs";
import HologramInterpreterError from "../errors/interpreter_error.mjs";
import Interpreter from "../interpreter.mjs";
import JsError from "../errors/js_error.mjs";
import JsInterop from "../js_interop.mjs";
import Mailbox from "./mailbox.mjs";
import NodeTable from "./node_table.mjs";
import Process from "./process.mjs";
import ProcessDictionary from "./process_dictionary.mjs";
import ProcessExit from "../errors/process_exit.mjs";
import ProcessNumber from "./process_number.mjs";
import RemoteAsk from "./remote_ask.mjs";
import Timer from "./timer.mjs";
import Type from "../type.mjs";
import Utils from "../utils.mjs";
import WaitingCall from "./waiting_call.mjs";

// Runs the processes of its thread with a trampoline: compiled code is split into blocks at its
// call sites, and the loop in run() calls one block after another, so a process's calls live on its
// own stack instead of the JS stack.
//
// The block contract compiled code follows:
// 1. A block is a JS function the loop calls with the running process's stack. It reads its
//    arguments from the register file Scheduler.state.x (x[0] is x0) and returns the next block to
//    run. Or it returns a label, a JS number: the next block is then the function on top of the
//    stack, which the loop pops and calls with the stack and the label. All the blocks of a compiled
//    function are one JS function, which starts at the label it's given, or at its first one when
//    given none, so it's the function's entry block too. The blocks of functions of one module that
//    call each other in a cycle can be one JS function together. The entry block of each of them is
//    then a function of its own, which starts the shared one at the function's first label.
// 2. Scheduler.state is {process, stack, x}: the running process, its stack and the register file.
//    The loop sets process and stack when it switches a process in, and callEntry() sets stack for
//    the time of a call. The object and the x array are never replaced, so compiled code may keep
//    them in a local.
// 3. A call pushes what the caller needs after the call (saved values, then its continuation) on the
//    stack and returns the callee's entry block. The continuation is a block, or a function and then
//    the label to call it with. A return puts the result in x[0] and returns stack.pop(), which is
//    the caller's continuation block or its label. A function whose JS function is the continuation,
//    under its label, may instead pop both and go on at that label in place, as the loop would run
//    it, but only when the code at that label reads nothing but x[0] and what it pops, and not its
//    thrown parameter, since the jump keeps the JS locals and parameters of the invocation that
//    returns. A function may also enter itself, or another function that shares its JS function, by
//    jumping to its entry, with the args in the JS locals instead of x. In a call that isn't a tail
//    call it pushes the same first. The frame layout is the compiled code's choice: the runtime only
//    places the bottom entry, the exit block, the one callEntry() puts below a call from JS, and the
//    frame markers (see 8), which compiled code pops like any continuation. Blocks are the only JS
//    functions on the stack: a saved value is a term or a plain JS value, never a bare function. That's
//    why a port that waits (see 11) has its WaitingCall there, not the functions in it. A saved
//    value may be a JS number too, like a handler's label. It's never taken for a continuation's
//    label, because a block pops its own saved values before it returns stack.pop().
// 4. When a process's first function returns, the exit block records x[0] as the process's result,
//    marks it done and returns null, which ends the loop for that process.
// 5. A block that has to wait returns Scheduler.pause(next): the process waits, and next is the
//    block it runs when Scheduler.resume(process, values) wakes it. Like a returned block, next can
//    be a label, with its function on top of the stack. The root process can't pause, and no process
//    can during a call from JS, so pause() raises then.
// 6. Registers aren't kept across a pause. A block that pauses keeps on the stack what it needs, and
//    resume's values are loaded into x[0..] when the process runs again. A process is switched out
//    only when it pauses or ends, so the loop never saves registers, and they are cleared when the
//    loop ends. Registers aren't kept across a call of a plain JS function either, like a port, since
//    it may call callEntry(): a block mustn't keep anything in x during such a call. The functions
//    marked "For blocks" here that only load registers or drop a frame are safe.
// 7. A function that can handle an error thrown while its callee runs has a catches property set to
//    true, and a call always pushes it with a label. When a block throws a HologramBoxedError, the
//    loop pops the stack down to the nearest such function and calls it with the stack, the label
//    that was above it and the error, with its frame on top of the stack as after a return. The
//    registers hold nothing it may use then. It handles the error or throws it again, and then the
//    loop looks further down.
// 8. The entry block of a compiled function defined with client stacktraces on is the one
//    tracedEntry() makes, and a non-tail call in compiled code enters a function, itself included,
//    through it. When client stacktraces are on at the call, it pushes a copy of the function's call
//    stack frame on the call stack and a frame marker on the process's stack. Then it goes on in the
//    function. The marker is a block that pops the call stack frame and returns to the caller, so a
//    return needs no code for it. Before a tail call to another function, with nothing of its own
//    left on the stack, the function calls Scheduler.dropFrame(), which takes both away. A tail call
//    to itself jumps to its own entry and keeps them. A call made with client stacktraces off has no
//    marker, and neither has any call of a function defined with them off.
// 9. A call whose target is known only at run time pushes what the caller needs after it, and
//    returns what callFun(), applyFun() or apply() returns: the target's entry block, or, for a
//    target that can't pause, the caller's continuation, with the result of the plain call in x[0].
//    A bad call raises. When the target is erlang:apply/2,3 itself, the function it calls counts as
//    the target. A tail call pushes nothing and uses callFunLast(), applyFunLast() or applyLast(),
//    which drop the caller's frame the way the BEAM does. A function that catches errors itself
//    mustn't push before a call that may raise in the same block, since its saved values would stay
//    on the stack. It asks funEntry(), applyFunEntry() or applyEntry() for the entry block first,
//    then either pushes and returns the entry, or, with null, makes the plain call.
// 10. erlang:yield/0 and erlang:hibernate/0,3 can pause the process. Their entry blocks are
//    Scheduler.yield, Scheduler.hibernateInPlace and Scheduler.hibernate, which compiled code returns
//    like the entry block of a compiled function. Where blocks run but can't pause, the entry blocks of
//    yield/0 and hibernate/3 call the ports.
//    hibernate/3 is implemented in C on the BEAM. As there, a tail call of it leaves the caller's frame:
//    the function doesn't call dropFrame(). In code that can pause, Scheduler.hibernate never returns
//    to its caller: it empties the stack down to the exit block.
//    yield/0 and hibernate/0 only call themselves in the BEAM file of erlang, and the BEAM's loader
//    turns each call of them into an instruction of the caller. So their blocks have no frame, and the
//    caller stays on the stack also for a tail call, so that stackFrames() finds it. A call through a fun
//    or an apply isn't such an instruction, so it enters the function itself, which has a frame: for
//    yield/0 that's the entry block Scheduler.yieldWithFrame, and hibernate/0 is a compiled function.
// 11. String.replace/3, elixir_erl_pass:no_parens_remote/2, file:format_error/1,
//    error_handler:undefined_function/3 and error_handler:undefined_lambda/3 are ported by hand and call
//    a function that can wait. Their entry blocks are Scheduler.replaceString, Scheduler.noParensRemote,
//    Scheduler.formatFileError, Scheduler.undefinedFunction and Scheduler.undefinedLambda, which call it
//    as a block. The one of Task.await/1, which is ported by hand too, is Scheduler.awaitTask.
//    IO.inspect/1,2,3, IO.warn/1,2 and IO.warn_once/3 can wait for an output device of the app's own
//    and for the app's String.Chars code, which makes the text of a label or a message, and the last
//    one for its message function too. Macro.inspect_atom/3 can wait for the escape function it's
//    given, and ErlangError.normalize/2 for the formatter that an error_info names.
//    Module.ParallelChecker.verify/1 can wait for the function it's given, which runs evaluated code.
//    The entry blocks of these, Scheduler.inspect1, inspect2, inspect3, warn1, warn2, warnOnce,
//    inspectAtom, normalizeError and verifyModules, run the port itself, with one more argument that
//    tells it whether it can wait. The port then returns its result, or a WaitingCall
//    (erts/waiting_call.mjs) with the call to wait for, which the block makes as a block.
//    All of these are used like the ones in 10, but on the BEAM they aren't implemented in C, so a tail
//    call of one drops the caller's frame first, as in 8.
// 12. A port that waits for a promise, defined with Interpreter.defineWaitingPort(), has an entry
//    block of its own, made by portEntry(). Compiled code, apply and captures use it like the entry
//    block of a compiled function that can pause, and it gets a call stack frame as in 8.
//    A port that can ask another slot, defined with Interpreter.defineAskingPort(), has one too, made by
//    askingPortEntry(). The block runs the port itself, with one more argument that tells it whether it
//    can wait. The port then returns its result, and the process doesn't pause, or a RemoteAsk
//    (erts/remote_ask.mjs) with the question, which the block asks. The call stack frame is there only
//    while the process waits for the answer. Elsewhere the port is called like any other, without that
//    argument. When the answer is in another slot it then raises, like process_info/2, or does what it can
//    without one, like link/1,2 and is_process_alive/1.
//
// An error no continuation catches fails its process, with the thrown value as the process's error.
// So does, at once, any other thrown value, like an error of the runtime, and anything thrown by a block that has
// already paused or ended its process. A block that returns null or undefined without pausing or
// ending its process is a runtime bug, which fails the process too.
//
// closeProcess() is the only place a process ends. It keeps why the process ended, as the exit reason
// the BEAM gives, and drops everything that holds the process. A process that failed with an error,
// a throw or an error of the runtime logs a crash report (see logCrash()). One that returned, failed
// with an exit or was ended by an exit signal logs nothing. Neither does one made by start() or a
// resident one, whose caller gets the error. Only that error has its report built (see
// HologramBoxedError), as nobody reads the one of any other process.
//
// closeProcess() runs no code of the app and sends nothing to a process. It takes the process fully apart,
// gives its ETS tables to their heirs, and collects what the end sends in a list of signals: what tells the
// processes on other slots that suspend it, what tells the timers on other slots that send to it, the
// ETS-TRANSFER messages to the heirs, the exit signals of the links, the DOWN messages of the monitors on it,
// then what takes its own monitors on processes of other slots and its suspends of them away.
// deliverExitSignals() sends them in that order. Only the timers on other slots of a process that it had
// suspended hear at once that they go on, like the local ones.
//
// link() links two processes, and a process that ends sends each process it's linked to an exit
// signal with its exit reason. exitSignal() sends one directly. What a signal does, as on the BEAM:
// 1. A kill sent with exitSignal() ends the process with the reason killed, trapping or not. Through
//    a link, kill is a reason like any other.
// 2. A process that traps exits gets the message {'EXIT', From, Reason}.
// 3. A normal reason does nothing, unless the process sent the signal to itself with exitSignal(),
//    of kind "exit".
// 4. Any other signal ends the process with the signal's reason.
// Signals are delivered at once. A process that a signal ends sends signals of its own, so they are
// handled from a list (see deliverExitSignals()), and a long chain of links doesn't grow the JS
// stack. The delivery can run code of the app, like when the data for an heir can't be written for another
// slot and is inspected instead. A signal that code sends joins the list that is being delivered, so it
// takes effect only after the ones before it, and the code goes on until then. When it takes away a link
// or a monitor whose signal is still in the list, the signal isn't delivered.
//
// A link between processes on two slots goes over the channel of the slots (see erts/remote_processes.mjs),
// and each side has its own entry. linkPid() puts the caller's in place at once, so an end of the caller
// right after it still sends its exit signal. unlinkPid() only marks the caller's, with an id, until the
// other side has answered that it has taken its own away. Meanwhile no exit signal gets through the link,
// also one that was on its way, and a link that the other side makes is ignored, since the unlink that is on
// its way takes it away there. A new linkPid() in that time makes the entry a normal one again, and the late
// answer, known by the id, doesn't take it away. An exit signal that comes before that answer is of the old
// link, so it's dropped too. When the other side has ended, one for the new link comes after the answer. So
// both sides come to the same state, whatever crosses on the way.
//
// What a link to a process that has ended does on another slot depends on the caller. One that doesn't trap
// exits and can wait asks the other slot to make its side of the link, see askToLink(). When the answer is that
// there's no such process, its entry goes away and the port raises noproc, as on one slot. Any other caller
// goes on at once and gets an exit signal with the reason noproc, also one that can't wait and doesn't trap
// exits. The caller's entry is in place while it waits too, so its end then still sends its exit signal, after
// the ask.
//
// The exit signals for other slots go through the same list as the others, and leave from the slot of the
// process that sends them, so they arrive after what it has sent before. Only an exit signal that code sends
// while a delivery runs it can arrive after a message that the code sends later, since it waits for its turn
// in the list. A reason that can't be written for another slot is inspected, and its text takes its place. No
// process runs when a signal arrives, so one for the root process is logged and dropped, as inside the loop.
//
// monitorPid() makes a monitor, and monitor() does for two processes on one slot. Its owner watches another
// process. When that process ends, the owner gets the message {'DOWN', Ref, process, Pid, Reason}, with the
// exit reason, after the EXIT messages of the links. The monitors on a process fire oldest first, as on the
// BEAM. A monitor that fired is gone, and so are the monitors a process made when it ends. These signals go
// on the same list as the exit signals, so a process gets them in the order they were sent. demonitor()
// takes a monitor away before it fires. A monitor can have a tag, a term that takes the place of 'DOWN' in
// the message.
//
// A monitor on a process of another slot goes over the channel of the slots, like a link. The owner has the
// entry with all that the DOWN message names, and the watched process has only the entry's key and the owner's
// number. The watched one's end sends the key with the reason, from its own slot, so it arrives after what the
// process has sent before. Then the monitor fires, or nothing happens when the entry is gone. So demonitor()
// and the owner's end take effect at once, also while a DOWN is on its way. They tell the other slot too, which
// forgets the monitor. One on a process that has ended fires with the reason noproc once the answer comes.
//
// alias() makes an alias of a process: a reference that messages can be sent to with sendToAlias().
// Its mode is "explicit_unalias", which keeps it until unalias(), or "reply", which also takes it
// away when one message has been sent through it. monitor() can make an alias of the monitor's
// owner too, with the monitor's reference. Its mode is "explicit_unalias", or "demonitor", which
// also takes it away when the monitor fires or demonitor() takes the monitor away, or
// "reply_demonitor", which is like "demonitor", and one message sent through it takes both the
// alias and the monitor away. unalias() leaves the monitor. The end of the process takes its
// aliases away. A message sent to an alias that is gone is dropped. An exit signal can be sent to
// the process of an alias too, with exitAlias(), which leaves the alias as it is.
//
// An alias can be made with the priority option. A message sent to it with that option too goes ahead
// of the ordinary messages in the mailbox, behind the priority ones that are there already. So does
// the 'EXIT' message of an exit signal sent to it with the option.
//
// A link has a priority option for each of its two sides. With it, the 'EXIT' message that side gets
// through the link goes ahead in the same way. The process that calls link() sets the option of its
// own side, anew on each call, and leaves the other side's as it is. A monitor has the option too,
// and with it the DOWN message goes ahead in the same way.
//
// The running process can't be ended in the middle of its code. When a signal it sends ends it too,
// as when it kills a process it's linked to, exitSignal() throws a ProcessExit once all the signals
// are delivered. No compiled code catches it, so it reaches the loop, which ends the process. For a
// signal that joined the list, it's the exitSignal() that started the delivery that throws.
//
// JS code calls a compiled function with callEntry(), which runs the blocks to the end of the call
// and returns the result. It works outside the loop and in JS code that a running block called, also
// inside another such call. The call is made by the current process, so it runs on that process's
// stack, above what's there, with its call stack, dictionary and mailbox. An error that no
// continuation of the call catches is thrown to the JS code, and the continuations below the call
// can catch it only when that code lets it through. No other process runs during a call.
//
// A call from JS can't wait, since the JS code under it can't stop in the middle. A receive in it can
// take a message that is in the mailbox and can have timeout 0, but pause(), and waitForMessage() when
// it would wait, raise a Hologram.MisuseError, which compiled code can catch like any other error.
//
// Each process has a PID, and the process table maps it to the process while the process lives. A
// spawned process gets the PID made from the next number of a counter that starts at 3 (see
// erts/process_number.mjs), and is the table's entry for that number. Numbers 1 and 2 are the standard
// output devices (see below). An action runs in its component's process, a resident one (see below). Code
// that runs outside the loop, like templates, init/2 and BytecodeRunner calls, runs as the root process:
// PID ERTS.INIT_PID (#PID<0.0.0>, number 0) in the page, never queued and never ending, with a mailbox but
// no entry. The root process of a web worker has a PID of its own, made from the worker's slot.
// Its stack is used only by the calls from JS, so it's empty outside them. Scheduler.current() is the
// running process, or the root process outside the loop, also during a call from JS, when
// state.process stays null. reset() starts the counter and the table over, makes a new root process,
// frees the registered and the global names and the global locks, and drops the aliases and the ETS
// tables. The counter also starts over in each page load, but each has its own creation (see
// NodeTable.clientCreation), so the PIDs of another page load or tab match no process here.
//
// A process, the root one included, can have one registered name. register() gives it, and
// lookupName() and sendToName() find the live process by it. unregister() frees the name, and so
// does the end of the process. The rules about which names and processes are valid are up to the
// callers.
//
// The spawn functions of erlang go through spawnDescribed(), which is given what the process runs as data
// instead of a block, so that it can be sent to another thread: {type: "fun", fun} for a fun without args,
// or {type: "apply", module, name, args} for erlang:apply/3, all terms. One sent to another slot (see
// erts/remote_processes.mjs) gets its PID here, but is only in the process table of the slot's thread, once
// the spawn has arrived there. Blocks of the runtime's own are spawned with spawn(), always here.
//
// A message goes straight to the mailbox only when its receiver lives on the slot that sends it. Any other
// goes over the channel of the two slots, also between two slots of one thread, which share a process
// table. So what one process sends another always takes one path, and can't arrive in another order. A PID
// has the slot in its number, and an alias in its reference.
//
// Each process has a group leader, the PID its output goes to. A spawned process takes the one its
// parent has at that time. The root process starts with the user device, and the devices have it too.
//
// Each process has an origin, the page and the user it works for (see erts/process.mjs), or null when it
// works for none. start() and runIn() are given it, and a spawned process takes the one its parent has
// at that time. The root process has none of its own, since it runs code of whatever page is there:
// what it spawns takes the one ERTS.pageOrigin gives at that time, or none without it, like in a
// worker. The exception is a callback JavaScript calls: withOrigin() gives the current process the
// origin of the code that made the callback while it runs. A server started on demand has none, since
// it serves every page.
//
// The standard output devices (erts/standard_devices.mjs) are in the process table under their names,
// user and standard_error, from the first time something could look for them (see installDevices()).
// They are native processes: no Erlang code runs in them, and a message sent to one goes to its
// handler at once. So the reply to an io_request is in the sender's mailbox when the send returns, and
// a receive that takes it never waits, also in the root process and in a call from JS. They can be
// linked and monitored like any other process, but no exit signal ends them or reaches them, since on
// the BEAM a supervisor would start them again.
//
// Only the page has the devices and the servers below. A web worker has neither in its process table, and
// finds no server by its name. The devices have the same PIDs in each thread, so a worker still knows the
// PIDs behind their names, and what is sent to those goes to the page. ERTS.INIT_PID is the page's root
// process in a worker too.
//
// A function that a request names runs in the process that sends it, not in the device as on the
// BEAM. So self(), the group leader and the process dictionary are the sender's, and it can't wait for
// a message. The sender of a message timer's message is the root process here, and so is the one of a
// request that comes from another slot.
//
// Some of OTP's and Elixir's servers, the ones in ON_DEMAND_SERVERS, start when something first asks
// for their name: lookupName() spawns the server, once its code (lib/hologram/kernel.ex) is on the
// page. Every use of a name but registeredNames() and unregister() goes through lookupName(), so each
// of them starts it. When it ends, the next ask starts a new one. For elixir_sup, kernel_sup,
// erl_signal_server and global_name_server that's because the BEAM stops the whole node then, which a
// page can't do. For elixir_config it's because its supervisor on the BEAM starts a new one. While a
// server lives without its name, nothing starts another. Its group leader is user, whoever asked for
// it, since on the BEAM its output doesn't go to the asker's group leader either. All of them but
// elixir_config trap exits from the start, not only once their code sets the flag, since on the BEAM
// they have set it before any code of the app runs. So an exit signal sent before the first run becomes
// a message too.
//
// The root process can be linked and sent exit signals like any other, but a signal that would end
// it doesn't. When the code it runs sent the signal, exitSignal() throws the ProcessExit, which stops
// that code, and the process goes on with the next. When the signal comes from inside the loop, or from
// stopResident(), it's logged with console.error and dropped. Its other links stay in both cases.
//
// Each process has its own call stack (erts/call_stack.mjs) and its own dictionary
// (erts/process_dictionary.mjs). The loop installs a process's frames and dictionary with
// CallStack.swap() and ProcessDictionary.swap() when it switches the process in, and takes them back
// when it switches it out. Outside the loop, the installed ones are the root process's. While a
// process is switched in, the root's are in its own fields, where process_info/2 reads them. reset()
// empties the root's dictionary, as it makes a new root process.
//
// A process receives the way the BEAM does, with a cursor (the save pointer) into its mailbox.
// peekMessage() gives the message at the cursor, nextMessage() moves the cursor past it,
// removeMessage() takes it out of the mailbox and resetReceive() moves the cursor back to the first
// message. A block that finds no matching message returns Scheduler.waitForMessage(next), and the
// process waits until a new message is sent to it. The cursor stays where it was, so the receive
// looks only at the new messages, a priority one included, although that one goes in before the
// ordinary ones (see erts/mailbox.mjs). Every receive ends with removeMessage() or resetReceive() (or
// an error that resets the cursor too), so the next receive starts at the first message. Only an error
// raised by the fun of prim_eval:'receive'/2 leaves the cursor where it was.
// takeMessage() is a whole receive with timeout 0 in one call, for demonitor's flush option.
//
// A receive that matches a reference the process has just made doesn't look at the messages older than
// the reference. reserveMarker() marks the end of the mailbox before the reference is made,
// bindMarker() ties the marker to the reference, useMarker() moves the cursor to the marker before the
// receive starts, and clearMarker() drops the marker after it.
//
// A receive can have a timeout: Scheduler.waitForMessage(next, timeout, timeoutNext). The first wait
// of the receive sets the deadline, and a message that wakes the process but doesn't match leaves it
// as it is. When the deadline passes while the process waits, the process runs timeoutNext. When it
// passes while the process is already woken by a message, the receive looks at the new messages
// first, and times out only when none matches. The block at timeoutNext has to call resetReceive(),
// which ends the receive like removeMessage() does and drops its timer.
//
// A message timer sends a message at a given time: startTimer() sets it, and readTimer() and
// cancelTimer() find it by its reference. A timer to a process is dropped when the process ends. A
// timer to a name belongs to no process, since the name is looked up only when the timer expires. A
// timer lives on the slot that set it, also one to a process on another slot, which tells it when the
// process ends, is suspended or goes on (see erts/remote_processes.mjs). Code on another slot finds that
// slot in the reference, and asks it to cancel or read the timer.
//
// suspend() keeps another process from running until unsuspend() has taken the suspend away. A
// process can suspend another one more than once, and several processes can suspend the same one: it
// goes on when all of their suspends are gone. The end of a process takes the suspends it made away.
// Only the queue and the timers know about suspends. A suspended process keeps its status, and what
// wakes a waiting one, like a message, makes it runnable as always, but it isn't queued until its last
// suspend is gone, and the loop skips one that was queued already. Messages wait in its mailbox, and an
// exit signal ends it at once, or becomes a message when it traps exits. The process that is switched
// in is never suspended, since only another process can suspend it and none runs meanwhile.
//
// suspendRemote() and unsuspendPid() do the same for a process on another slot. The suspender has the entry with
// the count, and the slot of the suspended one knows only who suspends it, so once the entry is confirmed, only
// the last resume goes over the channel. The entry is there from the first suspend on, but it's confirmed only
// once the slot has answered. A suspend before that asks too, so a caller that waits goes on only when the
// process is really suspended. When the process ends later, its slot says so before it sends the exit signals
// and the DOWN messages, so a suspender that got one of them has no entry left.
//
// When there's no such process, the answer to the last ask takes the entry away. The one to an earlier ask only
// takes its own suspend away, and never the last one: a process with a made-up PID can start between two asks,
// so the later one can still suspend it, and the suspender needs the entry to resume it.
//
// While a process is suspended, the timeout of its receive and the message timers to it are paused.
// They go on with the time they had left when its last suspend is gone, and a message timer set
// meanwhile starts then, with its full time. A message timer to a name goes on, also when a suspended
// process has the name. This is what OTP 29 does. OTP 28 pauses only the receive timeouts. But on
// OTP 29 a paused message timer can't be found by its reference, so a cancel says it's gone and its
// message still comes. Here readTimer() gives the time it has left, which stands still, and
// cancelTimer() cancels it.
//
// The root process and the standard output devices can be suspended like any other process, but it
// stops only the message timers to them, since the loop doesn't run their code. The root's code still
// runs, and a device still answers a message sent to it at once. The root never ends, so its suspends
// last until its code takes them away or reset() runs.
//
// A process waits for a JS promise with Scheduler.awaitPromise(promise, next), while the other processes
// go on. When the promise settles, the process goes on at next with the boxed value in x[0], or the
// error is thrown where the process waits. Both happen once the process runs again, so its
// continuations can catch the error, and one that boxing the value raises. A JS error becomes a
// Hologram.JSError with the stacktrace of the wait. A boxed error keeps the stacktrace it has already,
// and an error of the runtime fails the process. A message doesn't end the wait and stays in the
// mailbox. A promise that settles once the wait is over, because the process has ended or reset()
// dropped it, does nothing. Scheduler.awaitTerm(promise, next) is the same for a promise of the
// runtime's own that gives a term. It doesn't box the value, and an error that isn't a boxed one fails
// the process.
//
// A process waits in the same way for what only another slot can tell or do, with Scheduler.ask(slot, op,
// args, next). The slot answers in the turn in which the ask arrives, and nothing there waits. So processes
// that ask each other can't wait in a circle. An answer that comes once the wait is over does nothing.
//
// Where OTP's own code waits for such a thing, in a receive, its port posts a request with Scheduler.request()
// instead. The slot sends the result as a message, which only that receive takes. When the message has a term
// that the caller picked, which may not be fit for another thread, the port asks with
// Scheduler.askForMessage(), and this thread makes the message once the answer is there.
//
// Code that can't wait finds out whether a process of another slot is alive with isKnownAlive(), from what the
// threads tell each other of the processes that start and end (see erts/process_status.mjs). An end can be
// unknown for some milliseconds there, but not once something that came of it has arrived, like a DOWN. One
// that this thread has sent a kill to counts as ended at once.
//
// spawn(), spawnDescribed() and resume() called outside a running loop schedule one run() on a
// microtask. Inside a running loop they only queue, and the running loop takes the process. A call from
// JS outside the loop isn't a running loop, so the microtask runs the process after the call. Past the
// limit described next, a later run() takes it instead.
//
// In a build with the worker pool, the processes run for RUN_LIMIT milliseconds per turn of the event
// loop, and then the thread takes a break. So a worker reads the messages of the other threads, and the
// page handles events and paints, also while processes keep each other busy. The limit counts over all
// the run() calls of a turn, since a process that waits for a settled promise goes on in a microtask,
// which comes before all of that too. Only a task of its own shows that a turn is over, so the first
// run() of a turn posts a message to itself. Until it arrives, every run() shares the limit. Past the
// limit, the loop stops after the process it runs, and nothing schedules a run() on a microtask: the
// message runs what is queued. What is spawned or resumed meanwhile is queued behind the others.
// start(), runIn() and callEntry() work as at any other time outside the loop, and the limit doesn't stop
// them.
// A process that computes without pausing isn't interrupted.
//
// start() is for JS code outside the loop that needs the result of a function that may wait. It makes
// a process for the function and runs it at once, until it ends or first pauses, and no other process
// runs in that call. When the process ended, start() returns its result or throws its error.
// Otherwise it returns a promise, which settles once the process has ended. An exit of any kind, also
// a normal one or one by an exit signal, is an error here. The promise's handlers run in a microtask,
// so after the loop that ended the process. The promise never settles when reset() drops the process,
// and may never settle when the loop itself throws while it switches the process in or out, which would
// be a bug of the runtime and leaves a resident process in its turn.
// The processes that got queued during the call run on a microtask after it. start() raises while the
// loop runs and during a call from JS (see isBusy()).
//
// The caller of start() can give two functions to keep something of its own in step with the process:
// switchIn, called each time the process is switched in, and switchOut, called each time it's
// switched out, also when it ends. Scheduler.current() is the process in switchIn and the root process
// in switchOut. A throw of either fails the process, and the caller gets the error. When the process has
// already failed or exited by then, it keeps that outcome, and the error of switchOut is logged with
// console.error. The processes it spawns don't get them.
//
// A resident process stays between the calls of JS code, like a GenServer without a loop of its own.
// createResident() makes one that runs nothing yet, and each runIn() runs a function in it as its next
// turn, with the contract of start(): the function's result or error, or a promise of them. Its status is
// "idle" between turns. A turn ends when its function returns, which doesn't end the process. What a
// GenServer keeps between its callbacks stays: the dictionary, links, monitors, aliases, flags, the
// registered name, the group leader, message timers and ETS tables. The messages left in the mailbox, the
// receive's timer and the call stack are dropped, and a message that comes between turns is dropped too,
// since no receive is there to take it. The origin, switchIn and switchOut are given for each turn.
//
// The caller of createResident() gives a function that is called with each dropped message: one left at
// the end of a turn or one that comes between turns, which can also be a DOWN, an EXIT or the message of
// a timer. It's called in the root process, once the loop has ended or else in a microtask, so it never
// runs in the middle of a send or of the exit signals of a process that ends. The messages come in the
// order they were dropped in. An error it throws is logged with console.error. It isn't called for the
// messages left by a process that an error or an exit ends during a turn.
//
// An error, an exit (also a normal one) or an exit signal during a turn ends a resident process like any
// other, and an exit signal ends it between turns too. stopResident() ends it from outside, whether it
// traps exits or not, once the turn it's in is over. A turn given to a suspended process waits until its
// last suspend is gone.
//
// The outcome of a call is fixed when the turn or the process ends, so what happens to a resident process
// between that and the microtask of the promise doesn't change it.
//
// Hot state lives in module-level constants and lets rather than static private fields, which
// esbuild's target turns into WeakMap lookups.

// The servers that start when something asks for their name (see the header), by the name's string: the
// key of the function in the hologram_kernel module that starts each, and whether it traps exits.
const ON_DEMAND_SERVERS = new Map([
  ["elixir_config", {startKey: "start_elixir_config/0", trapExit: false}],
  ["elixir_sup", {startKey: "start_elixir_sup/0", trapExit: true}],
  [
    "erl_signal_server",
    {startKey: "start_erl_signal_server/0", trapExit: true},
  ],
  [
    "global_name_server",
    {startKey: "start_global_name_server/0", trapExit: true},
  ],
  ["kernel_sup", {startKey: "start_kernel_sup/0", trapExit: true}],
]);

// The call stack frame of Scheduler.formatFileError, as Interpreter.definePausableFunction() makes one.
const FORMAT_FILE_ERROR_FRAME = {
  module: "file",
  moduleIsAtom: true,
  function: "format_error",
  arityOrArgs: 1,
  file: null,
  line: null,
  errorInfo: null,
  hidden: false,
  site: 0,
};

// The call stack frame of Scheduler.inspect1, inspect2 and inspect3 while they wait. On the BEAM
// IO.inspect/1,2 tail call IO.inspect/3, so it's the one of all three.
const INSPECT_FRAME = {
  module: "IO",
  moduleIsAtom: false,
  function: "inspect",
  arityOrArgs: 3,
  file: null,
  line: null,
  errorInfo: null,
  hidden: false,
  site: 0,
};

// The call stack frame of Scheduler.warn1 and warn2 while they wait. On the BEAM IO.warn/1 tail calls
// IO.warn/2, so it's the one of both.
const WARN_FRAME = {...INSPECT_FRAME, function: "warn", arityOrArgs: 2};

// The call stack frame of Scheduler.warnOnce while its message function runs. Then it tail calls
// IO.warn/2, as on the BEAM, which has the frame above.
const WARN_ONCE_FRAME = {...INSPECT_FRAME, function: "warn_once"};

// The call stack frame of Scheduler.inspectAtom while its escape function runs.
const INSPECT_ATOM_FRAME = {
  ...INSPECT_FRAME,
  module: "Macro",
  function: "inspect_atom",
};

// The call stack frame of Scheduler.verifyModules while its function runs.
const VERIFY_MODULES_FRAME = {
  ...INSPECT_FRAME,
  module: "Module.ParallelChecker",
  function: "verify",
  arityOrArgs: 1,
};

// The call stack frame of Scheduler.normalizeError while it waits. The formatter runs in a step of the
// port with a frame of its own above it (see elixir/erlang_error.mjs).
const NORMALIZE_ERROR_FRAME = {
  ...INSPECT_FRAME,
  module: "ErlangError",
  function: "normalize",
  arityOrArgs: 2,
};

// The call stack frame of Scheduler.noParensRemote.
const NO_PARENS_REMOTE_FRAME = {
  module: "elixir_erl_pass",
  moduleIsAtom: true,
  function: "no_parens_remote",
  arityOrArgs: 2,
  file: null,
  line: null,
  errorInfo: null,
  hidden: false,
  site: 0,
};

// The call stack frame of Scheduler.yieldWithFrame.
const YIELD_FRAME = {
  ...FORMAT_FILE_ERROR_FRAME,
  module: "erlang",
  function: "yield",
  arityOrArgs: 0,
};

// For how many milliseconds processes run in one turn of the event loop (see the header).
const RUN_LIMIT = 5;

const state = {process: null, stack: null, x: []};

// The live spawned processes and the standard output devices by their number. The root process isn't
// in it.
const processTable = new Map();

// The live processes with a registered name, by the name's string.
const processNames = new Map();

// Whether the standard output devices are in the two maps above (see installDevices()).
let hasDevices = false;

// The aliases of the live processes by the map key of their reference. An entry is
// {process, mode, priority}: the process, the alias's mode (see the header) and whether it was made
// with the priority option of :erlang.alias/1, which is never so for the alias of a monitor.
const processAliases = new Map();

// Made when first needed, so ERTS.INIT_PID isn't read while the modules load (see ERTS.INIT_PID), and a web
// worker knows its slot, which its root's PID is made from. Null until then and after reset().
let rootProcess = null;

// The last process started for each name in ON_DEMAND_SERVERS, by the name's string. A name has none
// before the first.
const onDemandProcesses = new Map();

// The active message timers, paused ones included, by the map key of their reference. An entry is
// {timer, process, key, slot, remoteNumber}: the timer (erts/timer.mjs), the destination process, which is
// null for a name and for a process on another slot, the entry's key in this map, the slot that set the
// timer, and the number of the destination process when it's on another slot, or else null.
const messageTimers = new Map();

// Taking from the front is O(1) amortized: queueHead moves forward, and the taken entries are
// dropped once they are more than half of the array.
const queue = [];
let queueHead = 0;

let running = false;

// The list that deliverExitSignals() is going through, or null when it isn't running.
let activeSignals = null;

// The id of the last unlink of a process on another slot (see the header).
let lastUnlinkId = 0;

// The asks that have no answer yet, as a map from the id of each to the function that takes the answer, as a
// function that gives its term or throws its error. For Scheduler.ask() it's the wake() of the wait (see
// awaitSettled()), for Scheduler.askForMessage() it puts the message in the mailbox, and for
// Scheduler.suspendRemote() it settles the suspend first.
const pendingAsks = new Map();

// The id of the last ask. Never starts over, so an answer from before a reset() matches no later ask.
let lastAskId = 0;

// A callEntry() is in progress.
let calling = false;

// A run() is scheduled, on a microtask or at the end of the turn, and hasn't started yet.
let drainScheduled = false;

// The messages that resident processes dropped and that weren't reported yet, oldest first. An entry is
// {pid, message, onDroppedMessage}: the PID and the function of the process, which can have ended since,
// and the message. While there are any, the loop runs, reportDroppedMessages() does, or a microtask is
// scheduled to call it. Taken from the front like the queue's entries.
const droppedMessages = [];
let droppedMessagesHead = 0;

// A reportDroppedMessages() is in progress.
let reportingDropped = false;

// The channel whose message ends a turn of the event loop. Null before the first turn with a run() and
// after reset(), and always without the worker pool.
let turnChannel = null;

// The message that ends the turn is on its way.
let turnEndPosted = false;

// When the processes have run for long enough in this turn. Holds only while turnEndPosted is true.
let turnDeadline = 0;

function drain() {
  // reset() or a direct run() since this was scheduled leaves nothing for it to do.
  if (drainScheduled) {
    Scheduler.run();
  }
}

// Adds the message to the mailbox of a live process, and wakes the process when it waits for a
// message. An ordinary message goes last, and a priority one behind the other priority ones, ahead of
// the ordinary ones. A native process handles the message at once instead, and an idle one drops it.
// Terms are immutable, so the message isn't copied.
function deliver(process, message, isPriority = false) {
  if (process.handler !== null) {
    process.handler(message);
    return;
  }

  // A resident process between turns has no receive that could take it, and the next turn mustn't see it.
  if (process.status === "idle") {
    dropMessage(process, message);
    return;
  }

  process.mailbox.add(message, isPriority);

  if (process.waitingForMessage) {
    Scheduler.resume(process);
  }
}

// Takes an alias away from its process, by the map key of its reference.
function dropAlias(process, key) {
  processAliases.delete(key);
  process.aliases.delete(key);
}

// Takes away the alias of a monitor that fired or was taken away, by the monitor's entry, unless
// the alias has a mode that outlives the monitor.
function dropMonitorAlias({owner, key}) {
  const mode = processAliases.get(key)?.mode;

  if (mode === "demonitor" || mode === "reply_demonitor") {
    dropAlias(owner, key);
  }
}

// Records a message that a resident process drops, for reportDroppedMessages(). Calls nothing of the
// process's maker here, since an error of it would reach the sender, or leave the exit signals after the
// message undelivered.
function dropMessage(process, message) {
  const {pid, onDroppedMessage} = process;
  droppedMessages.push({pid, message, onDroppedMessage});

  // Otherwise endLoop() reports it, the report in progress, or the microtask that is scheduled already.
  if (!running && !reportingDropped && droppedMessages.length === 1) {
    queueMicrotask(reportDroppedMessages);
  }
}

// Takes a message timer out of the active ones. Its JS timeout keeps running unless it's cancelled.
function dropMessageTimer(entry) {
  messageTimers.delete(entry.key);

  if (entry.process !== null) {
    entry.process.timers.delete(entry);
  }

  if (entry.remoteNumber !== null) {
    ERTS.threads.remoteProcesses.unwatchTimer(
      entry.remoteNumber,
      entry.key,
      entry.slot,
    );
  }
}

// Frees the registered name of a process, if it has one.
function dropName(process) {
  if (process.registeredName !== null) {
    processNames.delete(Type.atomToString(process.registeredName));
    process.registeredName = null;
  }
}

// Takes out of the list that is being delivered the signals still to come for which the function returns true.
// Returns whether there were any.
function dropSignals(matches) {
  let isDropped = false;

  activeSignals?.forEach((signal, index) => {
    if (signal !== null && matches(signal)) {
      activeSignals[index] = null;
      isDropped = true;
    }
  });

  return isDropped;
}

// Ends the timeout of the process's current receive, if it has one.
function dropReceiveTimer(process) {
  if (process.receiveTimer !== null) {
    process.receiveTimer.cancel();
    process.receiveTimer = null;
    process.timeoutNext = null;
  }
}

// The boxed stacktrace for the exit reason of a boxed error, limited like any that code gets. Empty
// with client stacktraces off, when an error can still carry the frame that raised it or a trace
// given to erlang:raise/3.
function crashStacktrace(error) {
  return globalThis.Hologram.config.stacktraces
    ? Interpreter.boxStacktrace(error)
    : Type.list();
}

// Takes the process with the number out of the ones that suspend the target. When it was the last one, the
// target goes on.
function dropSuspender(target, number) {
  target.suspendedBy.delete(number);

  if (target.suspendedBy.size > 0) {
    return;
  }

  target.suspendedBy = null;
  resumeTimers(target);

  if (target.status === "runnable") {
    enqueue(target);
  }
}

// Drops every timer of a process that this thread has, for when it ends: the one of its current receive
// and the message timers set to send to it.
function dropTimers(process) {
  dropReceiveTimer(process);

  if (process.timers !== null) {
    for (const entry of process.timers) {
      entry.timer.cancel();
      messageTimers.delete(entry.key);
    }

    process.timers = null;
  }
}

// Notes that the process with the number suspends the target.
function addSuspender(target, number) {
  if (target.suspendedBy === null) {
    target.suspendedBy = new Set();
    pauseTimers(target);
  }

  target.suspendedBy.add(number);
}

// Counts one more suspend by the process of the one with the number.
function countSuspend(process, number, isConfirmed) {
  process.suspending ??= new Map();
  const entry = process.suspending.get(number);

  if (entry === undefined) {
    process.suspending.set(number, {
      count: 1,
      isConfirmed: isConfirmed,
      lastAskId: null,
    });
  } else {
    ++entry.count;
  }
}

// Takes one suspend by the process of the one with the number away. Returns whether it was the last one.
function uncountSuspend(process, number) {
  const entry = process.suspending.get(number);
  --entry.count;

  if (entry.count > 0) {
    return false;
  }

  process.suspending.delete(number);

  return true;
}

// Throws when the process has ended, since nothing would ever take a suspend of it away.
function assertCanSuspend(process) {
  if (process.exitReason !== null) {
    throw new HologramInterpreterError(
      "can't suspend from or on a process that has ended",
    );
  }
}

// Gives the ETS tables of a process that ended to their heirs, and adds the messages about it to the list of
// signals (see deliverExitSignals()).
function addTransfers(pid, signals) {
  for (const transfer of ERTS.etsTables.releaseOwnedBy(pid)) {
    signals.push({from: pid, kind: "transfer", ...transfer});
  }
}

// Frees what a process that ended holds outside the scheduler, given its own PID object: its ETS tables and
// fixations, system flags, global names and global locks. Adds the messages to the heirs of its tables to the
// list of signals. The process must be out of the process table, so one that is the heir of its own table
// counts as ended. It can run again for the same process, for one whose code went on after it ended (see
// runOnLoad() in erts/code_loader.mjs).
function releaseHeldBy(pid, signals) {
  addTransfers(pid, signals);
  ERTS.etsTables.releaseFixedBy(pid);
  ERTS.systemFlags.releaseHeldBy(pid);
  ERTS.globalNames.releaseOwnedBy(pid);
}

// Throws when the process has ended, since nothing would ever take a link of it away.
function assertCanLink(process) {
  if (process.exitReason !== null) {
    throw new HologramInterpreterError("can't link a process that has ended");
  }
}

// Throws when the process has ended, since nothing would ever take a monitor of it away.
function assertCanMonitor(process) {
  if (process.exitReason !== null) {
    throw new HologramInterpreterError(
      "can't monitor from or on a process that has ended",
    );
  }
}

// Ends a process that isn't switched in, with the reason term it ended for, drops everything that holds the
// process, and adds to the given list what tells its suspenders and the timers on other slots, then the
// messages to the heirs of its ETS tables, then the exit signals to the processes it was linked to, then the
// DOWN signals of the monitors on it, then what takes its own monitors and suspends on other slots away. Runs
// no code of the app and delivers none of these itself, so nothing sees the process half closed. Each later
// place that holds a process drops it here too.
function closeProcess(process, status, reason, signals) {
  process.status = status;
  process.exitReason = reason;
  process.next = null;
  process.x = null;
  process.waitingForMessage = false;
  process.awaiting = null;

  dropTimers(process);

  const homeSlot = slotOfProcess(process);

  if (process.suspendedBy !== null) {
    for (const number of process.suspendedBy) {
      if (ProcessNumber.homeSlot(number) === homeSlot) {
        findProcess(number).suspending.delete(process.id);
      } else {
        signals.push({from: process.id, kind: "remoteSuspendEnd", number});
      }
    }

    process.suspendedBy = null;
  }

  if (process.remoteTimers !== null) {
    signals.push({
      kind: "timers",
      timers: process.remoteTimers,
      fromSlot: homeSlot,
    });

    process.remoteTimers = null;
  }

  dropName(process);
  process.timeoutNext = null;

  process.stack = null;
  process.frames = null;
  process.dictionary = null;
  process.flags = null;
  process.switchIn = null;
  process.switchOut = null;
  process.onDroppedMessage = null;
  process.mailbox = null;
  processTable.delete(process.id);
  ERTS.threads?.processStatus.noteEnd(process.id);
  releaseHeldBy(process.pid, signals);

  if (process.aliases !== null) {
    for (const key of process.aliases) {
      processAliases.delete(key);
    }

    process.aliases = null;
  }

  if (process.links !== null) {
    const key = Type.encodeMapKey(process.pid);

    for (const {pid, unlinkId} of process.links.values()) {
      if (slotOfPid(pid, homeSlot) !== homeSlot) {
        // The unlink is on its way, and takes the link away on the other side too.
        if (unlinkId === null) {
          signals.push({
            from: process.id,
            reason,
            kind: "remoteLink",
            number: processNumber(pid),
          });
        }

        continue;
      }

      const linked = findProcess(processNumber(pid));

      // The receiving side of the link says whether the signal has priority.
      const isPriority = linked.links.get(key).priority;
      linked.links.delete(key);

      signals.push({
        from: process.pid,
        process: linked,
        reason,
        kind: "link",
        isPriority,
      });
    }

    process.links = null;
  }

  if (process.monitoredBy !== null) {
    for (const entry of process.monitoredBy.values()) {
      if (entry.owner === null) {
        signals.push({
          from: process.id,
          reason,
          kind: "remoteDown",
          key: entry.key,
          number: entry.ownerNumber,
        });

        continue;
      }

      entry.owner.monitors.delete(entry.key);
      dropMonitorAlias(entry);
      signals.push({
        from: process.pid,
        process: entry.owner,
        reason,
        kind: "down",
        entry,
      });
    }

    process.monitoredBy = null;
  }

  if (process.monitors !== null) {
    for (const {key, remoteNumber, target} of process.monitors.values()) {
      target?.monitoredBy.delete(key);

      if (remoteNumber !== null) {
        signals.push({
          from: process.id,
          kind: "remoteDemonitor",
          key,
          number: remoteNumber,
        });
      }
    }

    process.monitors = null;
  }

  if (process.suspending !== null) {
    for (const number of process.suspending.keys()) {
      if (ProcessNumber.homeSlot(number) === homeSlot) {
        dropSuspender(findProcess(number), process.id);
      } else {
        signals.push({from: process.id, kind: "remoteResume", number});
      }
    }

    process.suspending = null;
  }

  process.onEnd?.({
    status,
    result: process.result,
    error: process.error,
    exitReason: reason,
  });
}

// Delivers the signals in the list, along with the ones sent by the processes they end, which are added to
// the list on the way. A signal is {from, process, reason, kind, isPriority}, like the params of
// exitSignal(). The DOWN signal of a monitor is of kind "down" and has the monitor's entry as entry instead
// of isPriority. The message to the heir of an ETS table is of kind "transfer" and has the term and wrap of
// Scheduler.sendAnywayFor() instead of reason and isPriority. The ones for another slot have no process:
// "remoteLink", "remoteExit", "remoteDown", "remoteDemonitor", "remoteResume" and "remoteSuspendEnd" have the
// params of the RemoteProcesses function that sends them, and "timers" has the remoteTimers of a process that
// ended, and its slot as fromSlot. Returns the reason the running process has to end with, or null when it
// goes on. It's the caller that has to end it, since its code is still running. Called by code that a delivery
// runs, it only adds the signals to the list of that delivery and returns null, and the outer call returns the
// reason.
// runningProcess is null when no process's code runs, like when the signals come from another slot. The root
// process only logs its own then.
function deliverExitSignals(
  signals,
  // Null too when the loop is between two processes.
  runningProcess = running ? state.process : getRootProcess(),
) {
  if (activeSignals !== null) {
    for (const signal of signals) {
      activeSignals.push(signal);
    }

    return null;
  }

  let runningProcessReason = null;

  activeSignals = signals;

  try {
    // The list can grow on the way, and a reset() empties it.
    for (let i = 0; i < signals.length; ++i) {
      const signal = signals[i];

      // So that dropSignals() finds only the ones still to be delivered.
      signals[i] = null;

      if (signal !== null) {
        const reason = deliverSignal(signal, runningProcess, signals);

        // More than one signal can end it, and as on the BEAM the first one does.
        runningProcessReason ??= reason;
      }
    }
  } finally {
    // After a reset() in the meantime, it can be the list of another delivery.
    if (activeSignals === signals) {
      activeSignals = null;
    }
  }

  return runningProcessReason;
}

// Delivers the signals in the list that the running code sends. Throws a ProcessExit when they end the
// running process.
function deliverAndStop(signals) {
  const ownReason = deliverExitSignals(signals);

  if (ownReason !== null) {
    throw new ProcessExit(ownReason);
  }
}

// Delivers one signal for deliverExitSignals(), and adds the signals of a process it ends to the list.
// Returns the reason the running process has to end with because of it, or else null.
function deliverSignal(signal, runningProcess, signals) {
  switch (signal.kind) {
    case "remoteDemonitor":
      ERTS.threads.remoteProcesses.demonitor(signal);
      return null;

    case "remoteDown":
      ERTS.threads.remoteProcesses.sendDown(signal);
      return null;

    case "remoteExit":
      ERTS.threads.remoteProcesses.sendExit(signal);
      return null;

    case "remoteLink":
      ERTS.threads.remoteProcesses.sendLinkExit(signal);
      return null;

    case "remoteResume":
      ERTS.threads.remoteProcesses.resume(signal);
      return null;

    case "remoteSuspendEnd":
      ERTS.threads.remoteProcesses.sendSuspendEnd(signal);
      return null;

    case "timers":
      tellRemoteTimers(signal.timers, signal.fromSlot, "ended");
      return null;
  }

  const {process, from} = signal;

  // An earlier signal has ended it, or it's a native process, which can't end.
  if (process.exitReason !== null || process.handler !== null) {
    return null;
  }

  if (signal.kind === "transfer") {
    // The end of an heir that ended since then took care of the table. Its exitReason may not tell, see
    // isLive().
    if (Scheduler.isLive(process)) {
      Scheduler.sendAnywayFor(from, process, signal.term, signal.wrap);
    }

    return null;
  }

  if (signal.kind === "down") {
    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const {ref, type, item, tag, priority} = signal.entry;

    deliver(
      process,
      Type.tuple([tag ?? Type.atom("DOWN"), ref, type, item, signal.reason]),
      priority,
    );

    return null;
  }

  const reason = signalEndReason(signal);

  if (reason !== null) {
    if (process === runningProcess) {
      return reason;
    }

    if (process === rootProcess) {
      logIgnoredExit(from, reason);
    } else {
      closeProcess(process, "exited", reason, signals);
    }
  } else if (process.trapExit) {
    deliver(
      process,
      Type.tuple([Type.atom("EXIT"), from, signal.reason]),
      signal.isPriority,
    );
  }

  return null;
}

// Ends a process that isn't switched in, with the reason term it ended for, and every process that
// goes down with it through links. Returns the reason the running process has to end with, or null. It's
// always null between two processes. The root process's code didn't end the process, so an exit signal to
// the root is only logged.
function endProcess(process, status, reason) {
  const signals = [];
  closeProcess(process, status, reason, signals);

  return deliverExitSignals(signals, running ? state.process : null);
}

// Ends the turn of a resident process that isn't switched in, and gives the turn's result to the caller of
// runIn(). Drops what belongs to the turn: the messages it left, which get reported, with the cursor and
// the markers, its receive timer and its call stack. Then ends the process when stopResident() asked for it
// meanwhile.
function endResidentTurn(process) {
  const {onEnd, result} = process;

  process.status = "idle";
  process.next = null;
  process.x = null;
  process.waitingForMessage = false;
  process.awaiting = null;
  process.result = null;

  for (const message of process.mailbox.toArray()) {
    dropMessage(process, message);
  }

  process.mailbox = new Mailbox();
  dropReceiveTimer(process);
  process.frames = [];
  process.onEnd = null;
  process.switchIn = null;
  process.switchOut = null;

  onEnd({status: "done", result, error: null, exitReason: null});

  if (process.stopReason !== null) {
    endProcess(process, "exited", process.stopReason);
  }
}

// The block callEntry() puts below everything a call pushes: ends the call, with its result in x[0].
function callExit() {
  return null;
}

// Whether the running code can pause: it runs in a spawned process, and not in a call from JS.
function canPause() {
  return state.process !== null && !calling;
}

// Makes a runnable process that runs entry with args in x[0..], without queueing it. The rest is what
// its parent gives it, by default the current process. Without a number, it gets the next one of the acting
// slot. initialCall is the frame of the call it's spawned with, by default the one of a fun.
function createProcess(
  entry,
  args,
  {
    number = nextLocalNumber(),
    flags,
    groupLeader,
    initialCall = CallStack.newFrame("erlang", "apply", 2),
    origin,
    parent = null,
  } = spawnFields(),
) {
  const process = new Process(Scheduler.pidFor(number), number, entry, args);
  process.parent = parent;
  process.initialCall = initialCall;
  process.restingCall = initialCall;
  process.flags = flags;
  process.groupLeader = groupLeader;
  process.origin = origin;
  processTable.set(number, process);
  ERTS.threads?.processStatus.noteStart(number);
  process.stack.push(exitBlock);

  return process;
}

// The entry block of a process spawned with the given description (see Scheduler.spawnDescribed()).
// eslint-disable-next-line hologram/no-term-field-access -- not a term
function describedBlock({type, fun, module, name, args}) {
  return type === "fun"
    ? () => Scheduler.callFun(fun, [])
    : () => Scheduler.apply(module, name, args);
}

// The call stack frame of the call that a process with the given description is spawned with, for
// process_info/2. For a fun it's the one of erlang:apply/2, as on the BEAM.
// eslint-disable-next-line hologram/no-term-field-access -- not a term
function describedCall({type, module, name, args}) {
  return type === "fun"
    ? CallStack.newFrame("erlang", "apply", 2)
    : CallStack.newFrame(
        Type.atomToString(module),
        Type.atomToString(name),
        Type.listToArray(args).length,
      );
}

// Ends the loop, for the finally block of what ran it. Processes are still queued when only one was
// run, as start() does, or when the loop threw. enqueue() left them to this loop, or run() took over
// their microtask, so they get a new run() here. Then reports the messages dropped meanwhile. Never
// throws.
function endLoop() {
  running = false;
  state.process = null;
  state.stack = null;
  state.x.length = 0;

  if (queueHead < queue.length) {
    scheduleDrain();
  }

  reportDroppedMessages();
}

// Runs when the message of startTurn() arrives. What the last turn left in the queue starts a new one.
function endTurn() {
  turnEndPosted = false;
  drain();
}

// Puts a runnable process in the queue. Does nothing for one that is there already, and for a
// suspended one, which dropSuspender() queues later.
function enqueue(process) {
  if (process.isQueued || process.suspendedBy !== null) {
    return;
  }

  process.isQueued = true;
  queue.push(process);

  if (!running) {
    scheduleDrain();
  }
}

// Prints a PID the way Interpreter.inspect prints it.
function inspectPid(pid) {
  const [id, serial, creation] = pid.segments;

  const localIncarnationId = NodeTable.getLocalIncarnationId(
    pid.node,
    creation,
  );

  return `#PID<${localIncarnationId}.${id}.${serial}>`;
}

// The live process with the number in this thread, or null when there is none.
function findProcess(number) {
  const process = processTable.get(number);

  if (process !== undefined) {
    return process;
  }

  const root = getRootProcess();

  return number === root.id ? root : null;
}

// Whether an answer, given as in Scheduler.handleAnswer(), is true. An error counts as false.
function isTrueAnswer(takeTerm) {
  try {
    return Type.isTrue(takeTerm());
  } catch {
    return false;
  }
}

// Whether the exit signal that the end of the process with the PID sends through its link to the given
// process is still to be delivered.
function hasWaitingLinkExit(process, pid) {
  return (
    activeSignals?.some(
      (signal) => signal !== null && isLinkExit(signal, process, pid),
    ) ?? false
  );
}

// Whether the signal is an exit signal to the process through its link with the one with the PID.
function isLinkExit(signal, process, pid) {
  return (
    signal.kind === "link" &&
    signal.process === process &&
    Interpreter.isStrictlyEqual(signal.from, pid)
  );
}

function getRootProcess() {
  if (rootProcess === null) {
    const number = ProcessNumber.ofRoot(ERTS.threads?.ownSlot ?? 0);
    const pid = number === 0 ? ERTS.INIT_PID : Scheduler.pidFor(number);

    rootProcess = new Process(pid, number, null, []);
    rootProcess.x = null;
    rootProcess.status = "running";
    rootProcess.frames = null;
    rootProcess.initialCall = ERTS.initCall();

    rootProcess.groupLeader = ERTS.standardDevices.userPid;

    // Not null, which says that what it spawns has no origin either (see Scheduler.originForSpawn()).
    rootProcess.origin = undefined;
  }

  return rootProcess;
}

// Answers a message sent to the standard output device with the given PID. The device drops a message
// that isn't an io_request. As on the BEAM, only user takes a request whose sender isn't given by a
// PID, and it takes none for input from it.
function handleDeviceMessage(devicePid, message) {
  if (
    !Type.isTuple(message) ||
    Type.tupleSize(message) !== 4 ||
    !isAtomNamed(Type.tupleGet(message, 0), "io_request")
  ) {
    return;
  }

  const [_tag, from, replyAs, request] = Type.tupleToArray(message);

  const isFromPid = Type.isPid(from);

  if (!isFromPid && devicePid !== ERTS.standardDevices.userPid) {
    return;
  }

  const reply = ERTS.standardDevices.request(devicePid, request, isFromPid);

  try {
    sendReply(from, Type.tuple([Type.atom("io_reply"), replyAs, reply]));
  } catch (error) {
    // Code of the app that ran while the reply was written has ended the running process.
    if (ProcessExit.is(error)) {
      throw error;
    }

    // The reply can't be written for another slot. The request was carried out, so its sender goes on.
  }
}

// Puts the standard output devices in the process table and registers their names, unless they are
// there already. Everything that can find them, or could take their names, calls it first. They aren't
// put there while the modules load, for the same reason as the root process. Does nothing in a web worker,
// which has none (see the header).
function installDevices() {
  if (hasDevices || isInWorker()) {
    return;
  }

  hasDevices = true;

  for (const name of ERTS.standardDevices.registeredNames()) {
    const pid = ERTS.standardDevices.lookup(name);
    const process = new Process(pid, pid.segments[0], null, []);
    process.x = null;
    process.status = "waiting";
    process.frames = null;
    process.groupLeader = ERTS.standardDevices.userPid;
    process.initialCall = CallStack.newFrame("erlang", "apply", 2);
    process.handler = (message) => handleDeviceMessage(pid, message);

    processTable.set(process.id, process);
    Scheduler.register(name, process);
  }
}

// Whether this thread is a web worker, and not the page.
function isInWorker() {
  return ERTS.threads !== null && ERTS.threads.ownSlot !== 0;
}

// Marks the process done. The loop then ends it, or only its turn when it's a resident one.
function exitBlock() {
  const process = state.process;
  process.result = state.x[0];
  process.status = "done";

  return null;
}

// Marks the process failed with the thrown value, or exited when an exit signal ended it. The loop
// then ends it. A ProcessExit whose reason can't be read fails the process too. Never throws, since
// that would stop the loop before the process is ended.
function failProcess(process, error) {
  if (ProcessExit.is(error)) {
    try {
      process.exitReason = error.reason;
      process.status = "exited";

      return;
    } catch {
      // It's handled like any other thrown value.
    }
  }

  process.status = "failed";
  process.error = error;
}

// Fails the process, which is switched out, with what its switchOut threw. A process that has already
// failed or exited keeps its own outcome, and the error is logged. Never throws, also when
// console.error does, since that would stop the loop before the process is ended.
function failSwitchOut(process, error) {
  // It comes before the status is read, since the code it runs can send an exit signal to the process.
  settleForCaller(process, error);

  if (process.status !== "failed" && process.status !== "exited") {
    process.result = null;
    failProcess(process, error);

    return;
  }

  try {
    // As in logIgnoredExit(), the deferring flag can be on here. Then the error has no report yet.
    HologramBoxedError.withoutDeferring(() => {
      settleForCaller(process, error);

      console.error(
        `The switchOut of process ${inspectPid(process.pid)} raised an exception\n`,
        error,
      );
    });
  } catch {
    // There is nowhere left to report it.
  }
}

// The exit reason of a process that failed with a boxed error, as on the BEAM.
function boxedErrorReason(error) {
  // eslint-disable-next-line hologram/no-term-field-access -- not a term
  const value = error.value;

  switch (Type.atomToString(error.kind)) {
    case "exit":
      return value;

    case "throw":
      return Type.tuple([nocatchReason(value), crashStacktrace(error)]);

    default:
      return Type.tuple([value, crashStacktrace(error)]);
  }
}

// The exit reason of a process that failed with the thrown value. The BEAM has no case for a thrown
// value that isn't a boxed error, so that one gives {{js_error, Message}, []}. So does a boxed error
// that can't be read. Never throws, since that would stop the loop before the process is ended.
function failureReason(error) {
  if (HologramBoxedError.is(error)) {
    try {
      return boxedErrorReason(error);
    } catch {
      // It gets the reason of a value that isn't a boxed error.
    }
  }

  const message = Type.bitstring(Utils.jsErrorParts(error).message);

  return Type.tuple([
    Type.tuple([Type.atom("js_error"), message]),
    Type.list(),
  ]);
}

// Ends a block with the result of a plain call: returns from it to the continuation on the stack.
function finishPlainCall(result) {
  state.x[0] = result;
  return state.stack.pop();
}

// Takes away the running function's call stack frame when its tail call enters the given block, null
// when the called function can't pause. Returns the block.
function enterLast(entry) {
  if (entry !== null) {
    Scheduler.dropFrame();
  }

  return entry;
}

// The block tracedEntry() puts below everything a function pushes: pops the function's call stack
// frame when the function returns, and returns to its caller. All functions share it, so that the
// stack shows where a frame starts.
function frameMarker(stack) {
  CallStack.pop();
  return stack.pop();
}

// The text a crash report gives for a boxed error, in the format of Elixir's Logger. A throw nobody
// caught is reported as the error {nocatch, Value}, with the stacktrace of the throw. The text is worked
// out here, outside the process, as the server's Logger does, so it's read from a new error: the thrown
// one can have parts that were worked out inside the process.
function formatCrash(error) {
  const isThrow = Type.atomToString(error.kind) === "throw";
  const {stacktrace} = error;
  const previous = HologramBoxedError.deferring;

  // Nobody reads the report of the new error, or of one raised while the text is worked out.
  HologramBoxedError.deferring = true;

  try {
    const reported = HologramBoxedError.underived(
      // eslint-disable-next-line hologram/no-term-field-access -- not a term
      isThrow ? nocatchReason(error.value) : error.value,
    );

    reported.stacktrace = stacktrace;
    reported.maxTraceDepth = error.maxTraceDepth;
    reported.hint = error.hint;
    reported.rederive();

    // eslint-disable-next-line hologram/no-term-field-access -- not a term
    const {type, text} = reported;

    try {
      return Interpreter.formatBoxedError({
        type,
        text,
        // Without the limit of crashStacktrace(), but empty in the same case.
        stacktrace: globalThis.Hologram.config.stacktraces
          ? stacktrace
          : Type.list(),
      });
    } catch {
      // Formatting the stacktrace runs transpiled Elixir, which can raise on a term that resists it.
      return `** (${type}) ${text}`;
    }
  } finally {
    HologramBoxedError.deferring = previous;
  }
}

// The awaitPromise(), awaitTerm() and ask() of the scheduler. subscribe() is called with wake(), and makes the
// promise or the answer call it once with a function that gives the term, or throws. That function is called
// when the process runs again, so its errors are thrown to the continuations. The action is what the error
// for code that can't wait names.
function awaitSettled(next, action, subscribe) {
  if (!canPause()) {
    // So that a continuation that catches the error has its label, and a frame marker pops its frame. There
    // is no stack when no block runs.
    state.stack?.push(next);
    raiseCantPause(action);
  }

  const process = state.process;

  // Tells this wait from a later one of the same process.
  const token = {};

  // What the first call of wake() was given when it came before the process waits.
  let early = null;
  let isWaiting = false;

  const wake = (takeValue) => {
    if (!isWaiting) {
      early ??= takeValue;
      return;
    }

    if (process.awaiting !== token) {
      return;
    }

    process.next = () => finishPlainCall(takeValue());

    Scheduler.resume(process);
  };

  // On the stack until the process goes on, so that it's there whenever something can throw or ask what
  // the process is in: a continuation that catches errors gets its label, a frame marker pops its frame,
  // and stackFrames() reads the label.
  process.stack.push(next);

  // Before the process is marked, so a then() that throws does it while the process still runs.
  try {
    subscribe(wake);
  } catch (error) {
    // As with await in JS, what then() throws after it called back changes nothing. An exit signal
    // and an error of the runtime still go on.
    if (early === null || !HologramBoxedError.is(error)) {
      throw error;
    }
  }

  const paused = Scheduler.pause(returnToCaller);
  process.awaiting = token;
  isWaiting = true;

  // A promise's own then() can call back before it returns.
  if (early !== null) {
    wake(early);
  }

  return paused;
}

// Calls the lambda of a compiled fun that Interpreter.canCallFun() accepted with the args. The
// lambda must be a plain function that is there already. It's Interpreter.callCheckedFunSync() for
// such a fun, in fewer steps, which makes a call like lists:foldl/3 about a quarter faster.
function callPlainLambda(fun, args) {
  const env = fun.env;

  return env.length === 0 ? fun.lambda(...args) : fun.lambda(...args, ...env);
}

// The funEntry() of a fun that Interpreter.canCallFun() accepted with the args.
function callableFunEntry(fun, args) {
  // The page doesn't hold the fun's code, but the process's error handler can answer for it.
  if (fun.lambda === Interpreter.PENDING_LAMBDA) {
    const call = Interpreter.undefinedLambdaCall(fun, args);

    return call === null ? null : loadEntry(...call);
  }

  if (fun.lambda !== null) {
    return loadEntry(fun.lambda, args, fun.env);
  }

  const module = fun.capturedModule.startsWith(":")
    ? Type.atom(fun.capturedModule.slice(1))
    : Type.alias(fun.capturedModule);

  return namedFunctionEntry(module, fun.capturedFunction, args);
}

function isAtomNamed(term, name) {
  return Type.isAtom(term) && Type.atomToString(term) === name;
}

// The rest of Scheduler.formatFileError, for a reason with a line: calls the format_error/1 of the
// reason's module, and joins the line and the text it returns.
function callFormatError(stack) {
  const [reason] = state.x;
  const [, module, error] = Type.tupleToArray(reason);

  stack.push(reason, joinFormatErrorLine);

  return Scheduler.apply(module, Type.atom("format_error"), Type.list([error]));
}

// The rest of Scheduler.noParensRemote, for a module: calls its function, and tags the result.
function callNoParensRemote(stack) {
  const [module, name] = state.x;

  stack.push(tagNoParensResult);

  return Scheduler.apply(module, name, Type.list());
}

// Asks what a port's RemoteAsk says, and ends the port's block with the result that the answer gives.
function enterRemoteAsk(stack, {slot, op, args, finish}) {
  const next =
    finish === null ? stack.pop() : () => finishPlainCall(finish(state.x[0]));

  return Scheduler.ask(slot, op, args, next);
}

// Makes the call a port waits for, and goes on in finishWaitingCall() with its result, or in
// settleWaitingCall() when the port handles the call's errors too. A tail call takes the port's place
// instead, so nothing of the port is left on the stack.
function enterWaitingCall(stack, waitingCall) {
  if (waitingCall.finish === null) {
    Scheduler.dropFrame();
  } else if (waitingCall.recover === null) {
    stack.push(waitingCall, finishWaitingCall);
  } else {
    // A function that catches errors is always pushed with a label (see 7 in the header). This one
    // has a single place to go on at, so it doesn't read it.
    stack.push(waitingCall, settleWaitingCall, 0);
  }

  return waitingCall.enter(Scheduler);
}

// The continuation of enterWaitingCall() for a port that leaves the errors of its call to its caller.
function finishWaitingCall(stack) {
  return finishWaitingPort(stack, stack.pop().finish(state.x[0]));
}

// Ends the port's block with the result its WaitingCall gave, or makes the next call it waits for.
function finishWaitingPort(stack, result) {
  return result instanceof WaitingCall
    ? enterWaitingCall(stack, result)
    : finishPlainCall(result);
}

// The continuation of Scheduler.yieldWithFrame. Its frame is for stackFrames().
function finishYield(stack) {
  return stack.pop();
}

finishYield.frame = YIELD_FRAME;

// The continuation of enterWaitingCall() for a port that handles the errors of its call. The
// WaitingCall is off the stack before its functions run, so what they throw goes on to the caller.
function settleWaitingCall(stack, _label, thrown) {
  const waitingCall = stack.pop();

  return finishWaitingPort(
    stack,
    thrown === undefined
      ? waitingCall.finish(state.x[0])
      : waitingCall.recover(thrown),
  );
}

settleWaitingCall.catches = true;

// Makes the entry block of a port, which may return a WaitingCall when it's given true after its own
// args (see 11 in the header). In code that can't pause it's given false, so it makes a plain call
// instead. getPort returns the port. It's called on each call, since the ports aren't defined yet when
// the blocks are made. The port runs with a frame of its own, like in any plain call, and the given
// one is on the call stack while the call it waits for runs.
function waitingPortEntry(getPort, arity, frame) {
  return (stack) => {
    const result = getPort()(...state.x.slice(0, arity), canPause());

    return result instanceof WaitingCall
      ? Scheduler.tracedEntry(frame, () => enterWaitingCall(stack, result))(
          stack,
        )
      : finishPlainCall(result);
  };
}

// The continuation of callNoParensRemote().
function tagNoParensResult() {
  return finishPlainCall(Type.tuple([Type.atom("ok"), state.x[0]]));
}

// The continuation of callFormatError().
function joinFormatErrorLine(stack) {
  return finishPlainCall(Erlang_File["_join_line/2"](stack.pop(), state.x[0]));
}

// Loads the args, then the env values of a fun, into x[0..] and returns the entry block of the JS
// function, or returns null when it has none, which means the function can't pause (see
// Interpreter.definePausableFunction()).
function loadEntry(fun, args, env = []) {
  const entry = fun.entry;

  if (entry === undefined) {
    return null;
  }

  const x = state.x;

  for (let i = 0; i < args.length; ++i) {
    x[i] = args[i];
  }

  for (let i = 0; i < env.length; ++i) {
    x[args.length + i] = env[i];
  }

  return entry;
}

// Logs the crash report of a process that failed with the thrown value. An exit isn't a crash, so it
// logs nothing. The report of a value that isn't a boxed error has the value itself as well, and the
// one of a Hologram.JSError has the JS error it was made from, so the JS stack isn't lost. Never
// throws, also when console.error does, since that would stop the loop with processes still queued.
function logCrash(process, error) {
  const title = `Process ${inspectPid(process.pid)} raised an exception`;

  try {
    if (!HologramBoxedError.is(error)) {
      const {name, message} = Utils.jsErrorParts(error);

      // With more than one argument the first one is a format string, and the message can have a %
      // in it.
      console.error("%s", `${title}\n** (${name}) ${message}`, error);
    } else if (Type.atomToString(error.kind) !== "exit") {
      const report = `${title}\n${formatCrash(error)}`;
      const original = error.originalError;

      if (original === null) {
        console.error(report);
      } else {
        console.error("%s", report, original);
      }
    }
  } catch {
    // There is nowhere left to report it.
  }
}

// Logs an exit signal that would have ended the root process, with the reason it would have ended
// with. Never throws, also when console.error does, since that would leave the signals after it
// undelivered. A block of a process can send the signal, so the deferring flag can be on here, and a
// page can replace console.error with JS that reaches Elixir code. An error raised there can go
// straight to the browser, so it must have its report. logCrash() runs only with the flag off.
function logIgnoredExit(from, reason) {
  const title = `Process ${inspectPid(getRootProcess().pid)} can't end, so it ignored an exit signal from ${inspectPid(from)}`;

  try {
    const {message} = new ProcessExit(reason);

    HologramBoxedError.withoutDeferring(() =>
      console.error(`${title}\n${message}`),
    );
  } catch {
    // There is nowhere left to report it.
  }
}

// The scheduler's entry block for a port, by its module's atom text and its "name/arity", or null when
// it has none (see 10 and 11 in the header).
function schedulerEntry(moduleText, key) {
  switch (moduleText) {
    case "Elixir.ErlangError":
      return key === "normalize/2" ? Scheduler.normalizeError : null;

    case "Elixir.IO":
      switch (key) {
        case "inspect/1":
          return Scheduler.inspect1;

        case "inspect/2":
          return Scheduler.inspect2;

        case "inspect/3":
          return Scheduler.inspect3;

        case "warn/1":
          return Scheduler.warn1;

        case "warn/2":
          return Scheduler.warn2;

        case "warn_once/3":
          return Scheduler.warnOnce;

        default:
          return null;
      }

    case "Elixir.Macro":
      return key === "inspect_atom/3" ? Scheduler.inspectAtom : null;

    case "Elixir.Module.ParallelChecker":
      return key === "verify/1" ? Scheduler.verifyModules : null;

    case "Elixir.String":
      return key === "replace/3" ? Scheduler.replaceString : null;

    case "Elixir.Task":
      return key === "await/1" ? Scheduler.awaitTask : null;

    case "elixir_erl_pass":
      return key === "no_parens_remote/2" ? Scheduler.noParensRemote : null;

    case "erlang":
      switch (key) {
        case "hibernate/3":
          return Scheduler.hibernate;

        case "yield/0":
          return Scheduler.yieldWithFrame;

        default:
          return null;
      }

    case "error_handler":
      switch (key) {
        case "undefined_function/3":
          return Scheduler.undefinedFunction;

        case "undefined_lambda/3":
          return Scheduler.undefinedLambda;

        default:
          return null;
      }

    case "file":
      return key === "format_error/1" ? Scheduler.formatFileError : null;

    default:
      return null;
  }
}

// The entry block for a call of the module's function with the name (a JS string) and the args, with
// the args loaded into x[0..], or null when the function can't pause or the module's proxy doesn't
// have it. When the process's error handler or the module's $handle_undefined_function/2 answers for
// the function (see Interpreter.undefinedFunctionCall()), it's the entry block for the call of the
// handler. The proxy gives a stub with an entry of its own for a function it doesn't have, so it's
// asked first. erlang:apply/2,3 are plain functions that call their target, so the entry is the
// target's. The ports the scheduler has an entry block for (see 10 and 11 in the header) have no entry
// of their own, so the entry is the scheduler's.
function namedFunctionEntry(module, name, args) {
  if (name === "apply" && Type.atomToString(module) === "erlang") {
    switch (args.length) {
      case 2:
        return Scheduler.applyFunEntry(...args);

      case 3:
        return Scheduler.applyEntry(...args);
    }
  }

  const moduleProxy = Interpreter.moduleProxy(module);
  const key = `${name}/${args.length}`;

  if (moduleProxy === undefined || Interpreter.isUnexported(moduleProxy, key)) {
    const call = Interpreter.undefinedFunctionCall(module, name, args);

    if (call !== null) {
      return loadEntry(...call);
    }
  }

  if (moduleProxy === undefined || !(key in moduleProxy)) {
    return null;
  }

  const entry = schedulerEntry(Type.atomToString(module), key);

  return loadEntry(entry === null ? moduleProxy[key] : {entry}, args);
}

// Runs when the deadline of the process's current receive passes.
function handleReceiveTimeout(process) {
  // A message woke the process and it hasn't run yet. The receive looks at the new messages first,
  // and its next waitForMessage() sees that the deadline has passed.
  if (!process.waitingForMessage) {
    return;
  }

  process.next = process.timeoutNext;
  Scheduler.resume(process);
}

// Returns the number of the next process that the acting slot starts on itself.
function nextLocalNumber() {
  const slot = ownSlot();

  return ProcessNumber.next(slot, slot);
}

// The slot that the running code sends from, see Threads.actingSlot.
function ownSlot() {
  return ERTS.threads?.actingSlot ?? 0;
}

// Asks the slot for the acting one to run the handler of the op with the args. take() gets the answer (see
// pendingAsks). Returns the id of the ask. Raises, with nothing posted, when an arg can't be written.
function postAsk(slot, op, args, take) {
  const id = ++lastAskId;

  ERTS.threads.remoteProcesses.ask(
    slot,
    {id: id, op: op, args: args},
    ownSlot(),
  );

  pendingAsks.set(id, take);

  return id;
}

// The number that the PID is made from (see erts/process_number.mjs), or null when it belongs to another
// node or creation, or no process here gets its id or serial. A number past the safe integers would be
// rounded to the one of another process.
function processNumber(pid) {
  const [id, serial] = pid.segments;

  if (!Scheduler.isLocalPid(pid) || id >= ProcessNumber.ID_LIMIT) {
    return null;
  }

  const number = serial * ProcessNumber.ID_LIMIT + id;

  return Number.isSafeInteger(number) ? number : null;
}

// The reason the BEAM gives for a throw nobody caught.
function nocatchReason(value) {
  return Type.tuple([Type.atom("nocatch"), value]);
}

// In a web worker, the PID of the page's output device with the name (an atom), or null for any other name.
// Always null in the page, which has the devices among its processes.
function pageDevicePid(name) {
  return isInWorker() ? ERTS.standardDevices.lookup(name) : null;
}

// Pauses the timers of a process, for its first suspend: the one of its current receive and the
// message timers set to send to it.
function pauseTimers(process) {
  const now = performance.now();

  if (process.timers !== null) {
    for (const entry of process.timers) {
      entry.timer.pause(now);
    }
  }

  tellRemoteTimers(process.remoteTimers, slotOfProcess(process), "paused");
  process.receiveTimer?.pause(now);
}

// The result of a call that start() or runIn() made, by the outcome its process's onEnd was given. Throws
// the error it ended with, which runProcess() has settled. An exit signal gives an exit error with its
// reason, since a ProcessExit isn't reported when nothing catches it.
function outcomeResult({status, result, error, exitReason}) {
  switch (status) {
    case "done":
      return result;

    case "failed":
      throw error;

    default:
      throw new HologramBoxedError(exitReason, Type.atom("exit"));
  }
}

// Raises for code that canPause() is false for. The action is what it can't do.
function raiseCantPause(action) {
  Interpreter.raiseCantWaitHereError(action);
}

// Calls a function that runs the app's JS in a block, and returns its result. Elixir code can catch
// what that JS throws. The deferring flag is off meanwhile, as that JS can call back into Elixir code,
// where an error can get out to the browser without passing through the block.
function runAppJs(fn) {
  return HologramBoxedError.withoutDeferring(() => JsError.run(fn));
}

// The first block that runs the JS function with the args in a process, and the values to load for it. A
// function that can't pause has no entry block, and runs as the process's only block.
function callBlock(fun, args) {
  return fun.entry === undefined
    ? {block: () => finishPlainCall(fun(...args)), values: []}
    : {block: fun.entry, values: args};
}

// Runs a process that is ready to run its first block for JS code outside the loop, until it ends, ends its
// turn or first pauses. Returns the result or throws the error when it's over, and otherwise returns a
// promise of them. A suspended process isn't run: dropSuspender() queues it later. The options are the ones
// of Scheduler.start().
function runForCaller(
  process,
  {origin = Scheduler.originForSpawn(), switchIn = null, switchOut = null},
) {
  let outcome = null;
  let isOver = false;

  const ended = new Promise((resolve) => {
    process.onEnd = (given) => {
      outcome = given;
      resolve();
    };
  });

  process.origin = origin;
  process.switchIn = switchIn;
  process.switchOut = switchOut;

  if (process.suspendedBy === null) {
    running = true;

    try {
      // The process can wait, wherever this is called.
      Interpreter.withNoWaitPlace(null, () => runProcess(process));

      // Read before endLoop(), which can call code that ends a process that paused.
      isOver = outcome !== null;
    } finally {
      endLoop();
    }
  }

  // An exit signal can end the process while other code runs, so its error is made only in the promise's
  // microtask. The error of an exit then has its report built, and no frames of the other code.
  return isOver
    ? outcomeResult(outcome)
    : ended.then(() => outcomeResult(outcome));
}

// Gives the messages that resident processes dropped to the functions of their makers. Runs outside the
// loop. Such a function can run the loop itself, and the messages dropped there wait for their turn here,
// so the order stays. Never throws, also when console.error does.
function reportDroppedMessages() {
  if (reportingDropped) {
    return;
  }

  reportingDropped = true;

  try {
    // Read again each time, since a report can add messages, and reset() empties the list.
    while (droppedMessagesHead < droppedMessages.length) {
      reportDroppedMessage(takeDroppedMessage());
    }
  } finally {
    reportingDropped = false;
  }
}

// Reports one entry of droppedMessages. Never throws.
function reportDroppedMessage({pid, message, onDroppedMessage}) {
  try {
    // As in logIgnoredExit(), the deferring flag can be on here.
    HologramBoxedError.withoutDeferring(() => {
      try {
        onDroppedMessage(message);
      } catch (error) {
        // An error can come here without its report also with the flag off.
        try {
          HologramBoxedError.settle(error, false);
        } catch {
          // JS code changed the error so that it can't be read. It's logged all the same.
        }

        console.error(
          `The onDroppedMessage of process ${inspectPid(pid)} raised an exception\n`,
          error,
        );
      }
    });
  } catch {
    // There is nowhere left to report it.
  }
}

// Runs blocks of the process, from the given one on, until one returns null or undefined, and returns
// that value. An error goes to the nearest continuation that catches it above base, a length of the
// process's stack. When there is none, the error is thrown, with the stack cut to base.
//
// The deferring flag is on while the blocks run (see HologramBoxedError), so an error that a
// continuation catches doesn't build its report. Neither does the error thrown here: the caller
// settles it when somebody gets it. The flag is written directly in the finally block, since a call
// there could overflow the JS stack and leave it on.
function runBlocks(process, block, base) {
  const stack = process.stack;
  const previousDeferring = HologramBoxedError.deferring;
  HologramBoxedError.deferring = true;

  try {
    for (;;) {
      try {
        while (block !== null && block !== undefined) {
          block =
            typeof block === "number"
              ? stack.pop()(stack, block)
              : block(stack);
        }

        return block;
      } catch (error) {
        block = unwind(process, error, base);

        if (block === null) {
          throw error;
        }
      }
    }
  } finally {
    HologramBoxedError.deferring = previousDeferring;
  }
}

// Runs a runnable process until it pauses or ends, and ends it then, or only its turn when it's a resident
// one whose function returned. The loop is running: the caller has set the flag, and calls endLoop()
// afterwards.
function runProcess(process) {
  // It holds its call stack and dictionary only while a process is switched in. The dictionary is null
  // also when it's empty, so only root.frames tells whether a process is switched in.
  const root = getRootProcess();

  try {
    // Switching the process in. Anything else that has to follow the running process goes here
    // and in the switch out below.
    state.process = process;
    state.stack = process.stack;
    root.frames = CallStack.swap(process.frames);
    process.frames = null;
    root.dictionary = ProcessDictionary.swap(process.dictionary);
    process.dictionary = null;

    // Everything that runs the process is in here, so what it throws fails the process. The error of a
    // process run by start() or runIn() gets its report before failProcess(), as code in it can catch
    // errors only while the process is running, and while the process is switched in, as message/1 can
    // read what belongs to the process.
    try {
      // Code can catch errors only while the process is running, also code that switchIn calls.
      process.status = "running";
      process.restingCall = null;
      process.hibernating = false;

      // It comes before the registers are loaded, since it can change them by calling compiled code.
      process.switchIn?.();

      const values = process.x;

      if (values !== null) {
        const x = state.x;

        for (let i = 0; i < values.length; ++i) {
          x[i] = values[i];
        }

        // Drops the higher registers an earlier process left behind.
        x.length = values.length;
        process.x = null;
      }

      const block = process.next;
      process.next = null;

      const returned = runBlocks(process, block, 0);

      if (process.status === "running") {
        failProcess(
          process,
          new HologramInterpreterError(
            `a block returned ${returned} without pausing or ending its process`,
          ),
        );
      }
    } catch (error) {
      settleForCaller(process, error);
      failProcess(process, error);
    }

    // Switching the process out.
    process.frames = CallStack.swap(root.frames);
    process.dictionary = ProcessDictionary.swap(root.dictionary);
    root.frames = null;
    root.dictionary = null;
    state.process = null;
    state.stack = null;
  } finally {
    // Puts the root process's call stack and dictionary back when something threw with the process
    // switched in.
    if (root.frames !== null) {
      CallStack.swap(root.frames);
      ProcessDictionary.swap(root.dictionary);
      root.frames = null;
      root.dictionary = null;
      state.process = null;
      state.stack = null;
    }
  }

  try {
    process.switchOut?.();
  } catch (error) {
    failSwitchOut(process, error);
  }

  if (process.status === "done" && process.isResident) {
    endResidentTurn(process);
  } else if (process.status === "done") {
    endProcess(process, "done", Type.atom("normal"));
  } else if (process.status === "exited") {
    endProcess(process, "exited", process.exitReason);
  } else if (process.status === "failed") {
    endProcess(process, "failed", failureReason(process.error));

    // The caller of start() or runIn() reports the error itself.
    if (process.onEnd === null) {
      logCrash(process, process.error);
    }
  }
}

// Lets the timers paused by pauseTimers(), and the ones set since, go on. When a message timer and the
// receive have the same time left, the message comes first, so the receive can still take it.
function resumeTimers(process) {
  const now = performance.now();

  if (process.timers !== null) {
    for (const entry of process.timers) {
      entry.timer.resume(now);
    }
  }

  tellRemoteTimers(process.remoteTimers, slotOfProcess(process), "resumed");
  process.receiveTimer?.resume(now);
}

// Schedules a run(), unless one is scheduled already: on a microtask, or past the limit of this turn,
// when the message that ends it arrives.
function scheduleDrain() {
  if (drainScheduled) {
    return;
  }

  drainScheduled = true;

  if (!turnEndPosted || performance.now() < turnDeadline) {
    queueMicrotask(drain);
  }
}

// Sends the exit signal, one of kind "remoteExit" (see RemoteProcesses.sendExit()), from the acting slot. It
// goes through the list, since the text of a reason that can't be written comes from code of the app.
function sendRemoteExit(signal) {
  if (ERTS.threads.canHaveProcess(signal.slot)) {
    deliverAndStop([{...signal, kind: "remoteExit", fromSlot: ownSlot()}]);
  }
}

// Sends the message from the given slot of this thread to the process with the PID (see Scheduler.send()).
function sendFrom(slot, pid, message, isPriority = false) {
  if (slotOfPid(pid, slot) !== slot) {
    ERTS.threads.remoteProcesses.send(
      processNumber(pid),
      message,
      isPriority,
      slot,
    );

    return;
  }

  Scheduler.deliverTo(pid, message, isPriority);
}

// Sends the message from the given slot of this thread to the process registered under the name (see
// Scheduler.sendToName()).
function sendToNameFrom(slot, name, message) {
  const process = Scheduler.lookupName(name);

  if (process === null) {
    const devicePid = pageDevicePid(name);

    if (devicePid === null) {
      return false;
    }

    sendFrom(slot, devicePid, message);
  } else {
    sendToProcessFrom(slot, process, message);
  }

  return true;
}

// Sends the message from the given slot of this thread to the process, which is one of this thread, on
// whichever of its slots. Raises when the message can't be written for another slot.
function sendToProcessFrom(slot, process, message) {
  if (slotOfProcess(process) === slot) {
    deliver(process, message);
  } else {
    ERTS.threads.remoteProcesses.send(process.id, message, false, slot);
  }
}

// Sends a device's reply to a PID, an alias, a registered name or a {name, node} tuple. The reply is dropped when
// it can't be sent. On the BEAM the device would crash on some of those, and be started again. Raises when the
// reply can't be written for another slot.
function sendReply(dest, reply) {
  if (Type.isPid(dest)) {
    Scheduler.send(dest, reply);
    return;
  }

  if (Type.isReference(dest)) {
    Scheduler.sendToAlias(dest, reply);
    return;
  }

  if (Type.isAtom(dest)) {
    Scheduler.sendToName(dest, reply);
    return;
  }

  if (
    Type.isTuple(dest) &&
    Type.tupleSize(dest) === 2 &&
    Type.isAtom(Type.tupleGet(dest, 0)) &&
    isAtomNamed(Type.tupleGet(dest, 1), NodeTable.CLIENT_NODE)
  ) {
    Scheduler.sendToName(Type.tupleGet(dest, 0), reply);
  }
}

// Builds the report of an error that is about to end the process, when the process runs for the caller of
// start() or runIn(), who gets the error. When the call was made with the deferring flag on, the code
// that turned it on builds the report.
function settleForCaller(process, error) {
  if (process.onEnd === null) {
    return;
  }

  try {
    HologramBoxedError.settleEnding(error, HologramBoxedError.deferring);
  } catch {
    // JS code changed the error so that it can't be read. The process has to end all the same.
  }
}

// The reason the exit signal ends its process with, or null when it doesn't end it.
function signalEndReason({from, process, reason, kind}) {
  if (kind !== "link" && isAtomNamed(reason, "kill")) {
    return Type.atom("killed");
  }

  if (process.trapExit) {
    return null;
  }

  if (isAtomNamed(reason, "normal")) {
    const isSentToItself =
      kind === "exit" &&
      Type.encodeMapKey(from) === Type.encodeMapKey(process.pid);

    return isSentToItself ? reason : null;
  }

  return reason;
}

// What a process gets from the current one when that spawns it now, for createProcess(). The flags are the
// defaults that the system flags give at this moment.
function spawnFields() {
  return {
    flags: ERTS.systemFlags.changedProcessFlags(),
    groupLeader: Scheduler.current().groupLeader,
    origin: Scheduler.originForSpawn(),
    parent: Scheduler.current().pid,
  };
}

// The slot that the process with the PID lives on, for code that acts for the given slot. A PID that is no
// process's here counts as one of that slot, where no process is found for it.
function slotOfPid(pid, slot) {
  const number = ERTS.threads === null ? null : processNumber(pid);

  return number === null ? slot : ProcessNumber.homeSlot(number);
}

// The slot that the process, one of this thread, lives on.
function slotOfProcess(process) {
  return ProcessNumber.homeSlot(process.id);
}

// Puts an entry for the link to the process with the PID in the process's links, in place of the one that is
// there. relinkedId is as in the entry (see erts/process.mjs).
function setLink(process, pid, isPriority, relinkedId = null) {
  process.links ??= new Map();

  process.links.set(Type.encodeMapKey(pid), {
    pid: pid,
    priority: isPriority,
    unlinkId: null,
    relinkedId: relinkedId,
  });
}

// Puts the entry of a monitor in its owner's monitors, along with the alias that the options ask for, and
// returns it. See Scheduler.monitor() for the params and the entry. target is null for a process on another
// slot, which has the number remoteNumber.
function setMonitor(
  owner,
  target,
  remoteNumber,
  ref,
  type,
  item,
  {tag = null, alias = null, priority = false},
) {
  const entry = {
    ref,
    owner,
    target,
    remoteNumber,
    type,
    item,
    key: Type.encodeMapKey(ref),
    tag,
    priority,
  };

  owner.monitors ??= new Map();
  owner.monitors.set(entry.key, entry);

  // The priority option of a monitor is for its DOWN, not for the messages sent to its alias.
  if (alias !== null) {
    Scheduler.alias(owner, ref, alias, false);
  }

  return entry;
}

// Puts the process's own side of a link to the one with the PID, which lives on another slot, in place. Returns
// whether the other slot has to hear of it, false when the two are linked already, so only the priority option
// can change.
function setRemoteLink(process, pid, isPriority) {
  assertCanLink(process);

  const previous = process.links?.get(Type.encodeMapKey(pid));

  setLink(
    process,
    pid,
    isPriority,
    previous?.unlinkId ?? previous?.relinkedId ?? null,
  );

  return previous?.unlinkId !== null;
}

// Starts the server that has the name (a string) in ON_DEMAND_SERVERS, registered from the start, so
// what's sent to it before it runs waits in its mailbox. Its trap_exit flag is set from the start too, so
// that goes for exit signals as well. Returns its process, or null when there's no such server or the
// page doesn't have its code. The key has to be the module's own, since a module gives a stub for a
// function it doesn't have. Returns null too when the last one still lives, so when unregister() took
// its name, and in a web worker (see the header).
function startOnDemand(nameText) {
  const server = ON_DEMAND_SERVERS.get(nameText);

  if (server === undefined || isInWorker()) {
    return null;
  }

  if (onDemandProcesses.get(nameText)?.exitReason === null) {
    return null;
  }

  const module = Interpreter.moduleProxy("hologram_kernel");

  if (module === undefined || !Object.hasOwn(module, server.startKey)) {
    return null;
  }

  const process = Scheduler.spawn(module[server.startKey].entry, []);
  process.trapExit = server.trapExit;
  process.groupLeader = ERTS.standardDevices.userPid;
  process.origin = null;
  Scheduler.register(Type.atom(nameText), process);
  onDemandProcesses.set(nameText, process);

  return process;
}

// Starts the limit of this turn of the event loop, and posts the message that ends the turn.
function startTurn() {
  if (turnChannel === null) {
    turnChannel = new MessageChannel();
    turnChannel.port1.onmessage = endTurn;
  }

  turnEndPosted = true;
  turnDeadline = performance.now() + RUN_LIMIT;
  turnChannel.port2.postMessage(null);
}

// Tells the timers on other slots, given as the remoteTimers of the process on homeSlot that they send to, what
// has happened to it: "ended", "paused" or "resumed".
function tellRemoteTimers(remoteTimers, homeSlot, event) {
  if (remoteTimers !== null) {
    const keysBySlot = new Map();

    for (const [key, slot] of remoteTimers) {
      if (!keysBySlot.has(slot)) {
        keysBySlot.set(slot, []);
      }

      keysBySlot.get(slot).push(key);
    }

    for (const [slot, keys] of keysBySlot) {
      ERTS.threads.remoteProcesses.tellTimers(slot, keys, event, homeSlot);
    }
  }
}

function takeDroppedMessage() {
  const entry = droppedMessages[droppedMessagesHead];
  droppedMessages[droppedMessagesHead] = undefined;
  ++droppedMessagesHead;

  if (droppedMessagesHead === droppedMessages.length) {
    droppedMessages.length = 0;
    droppedMessagesHead = 0;
  } else if (droppedMessagesHead * 2 > droppedMessages.length) {
    droppedMessages.splice(0, droppedMessagesHead);
    droppedMessagesHead = 0;
  }

  return entry;
}

function takeFromQueue() {
  const process = queue[queueHead];
  queue[queueHead] = undefined;
  ++queueHead;
  process.isQueued = false;

  if (queueHead === queue.length) {
    queue.length = 0;
    queueHead = 0;
  } else if (queueHead * 2 > queue.length) {
    queue.splice(0, queueHead);
    queueHead = 0;
  }

  return process;
}

// The block that goes on at the continuation on top of the stack, with x as it is.
function returnToCaller(stack) {
  return stack.pop();
}

// Pops the running process's stack down to the nearest function above base that catches errors, along
// with the call stack frames of the functions above it. Returns the block that runs the function with
// its label and the error. When there is none, or the error can't be caught, pops the stack down to
// base and returns null.
function unwind(process, error, base) {
  const canCatch = process.status === "running" && HologramBoxedError.is(error);

  const stack = process.stack;
  let above;

  while (stack.length > base) {
    const entry = stack.pop();

    if (entry === frameMarker) {
      CallStack.pop();
    } else if (
      canCatch &&
      typeof entry === "function" &&
      entry.catches === true
    ) {
      const label = above;
      return () => entry(stack, label, error);
    }

    above = entry;
  }

  return null;
}

export default class Scheduler {
  // The entry blocks of IO.inspect/1,2,3, which can wait for an output device of the app's own, and
  // for the String.Chars code of a label.
  static inspect1 = waitingPortEntry(
    () => Elixir_IO["inspect/1"],
    1,
    INSPECT_FRAME,
  );
  static inspect2 = waitingPortEntry(
    () => Elixir_IO["inspect/2"],
    2,
    INSPECT_FRAME,
  );
  static inspect3 = waitingPortEntry(
    () => Elixir_IO["inspect/3"],
    3,
    INSPECT_FRAME,
  );

  // The entry block of Macro.inspect_atom/3, which can wait for the escape function it's given.
  static inspectAtom = waitingPortEntry(
    () => Elixir_Macro["inspect_atom/3"],
    3,
    INSPECT_ATOM_FRAME,
  );

  // The entry block of ErlangError.normalize/2, which can wait for the formatter that an error_info
  // names. The port is in the error bundle, so it's never imported here. Until that is loaded, the
  // module's proxy gives a stub that loads it (see ErrorCode).
  static normalizeError = waitingPortEntry(
    () => globalThis.Elixir_ErlangError["normalize/2"],
    2,
    NORMALIZE_ERROR_FRAME,
  );

  // For the code table (see erts/code_table.mjs), which looks for the processes that run old code.
  static processTable = processTable;

  // Gives the marker that a process with the given entry starts with, or undefined for none. The code
  // loader sets it (see CodeLoader.install()), so the runtime, which every page has, holds nothing of the
  // loader. Null on a page without the loader.
  static startMarker = null;

  static state = state;

  // The entry block of Module.ParallelChecker.verify/1, which can wait for the function it's given. It
  // runs the code that the functions of Code evaluate.
  static verifyModules = waitingPortEntry(
    () => Elixir_Module_ParallelChecker["verify/1"],
    1,
    VERIFY_MODULES_FRAME,
  );

  // The entry blocks of IO.warn/1,2 and IO.warn_once/3, which can wait for an output device of the
  // app's own, and for the String.Chars code of the message. The last one can wait for its message
  // function too.
  static warn1 = waitingPortEntry(() => Elixir_IO["warn/1"], 1, WARN_FRAME);
  static warn2 = waitingPortEntry(() => Elixir_IO["warn/2"], 2, WARN_FRAME);
  static warnOnce = waitingPortEntry(
    () => Elixir_IO["warn_once/3"],
    3,
    WARN_ONCE_FRAME,
  );

  // Makes the side of a link that the process with the PID has, for the one with the PID fromPid, which has made
  // the link on another slot. Returns false, with nothing done, when the process has ended.
  static acceptLink(pid, fromPid) {
    const process = Scheduler.lookup(pid);

    if (process === null) {
      return false;
    }

    // An entry that waits for the answer to an unlink stays too, see the header.
    if (!process.links?.has(Type.encodeMapKey(fromPid))) {
      setLink(process, fromPid, false);
    }

    return true;
  }

  // Has the process with the PID suspended by the one with the PID fromPid, which lives on another slot. Returns
  // false, with nothing done, when the process has ended.
  static acceptSuspend(pid, fromPid) {
    const process = Scheduler.lookup(pid);

    if (process === null) {
      return false;
    }

    addSuspender(process, processNumber(fromPid));

    return true;
  }

  // Makes the reference ref an alias of a live process. See the header for the modes. priority is
  // whether it was made with the priority option. Throws when the process has ended, since nothing
  // would ever take that alias away.
  static alias(process, ref, mode, priority) {
    if (process.exitReason !== null) {
      throw new HologramInterpreterError(
        "can't make an alias of a process that has ended",
      );
    }

    const key = Type.encodeMapKey(ref);
    processAliases.set(key, {process, mode, priority});

    process.aliases ??= new Set();
    process.aliases.add(key);
  }

  // For blocks: ends the block with a call of erlang:apply/3 with the given terms. Returns the
  // function's entry block, with the args loaded into x[0..], or makes the plain call when the
  // function can't pause, and returns the continuation on the stack. A bad call raises.
  static apply(module, name, argsList) {
    return (
      Scheduler.applyEntry(module, name, argsList) ??
      finishPlainCall(Interpreter.applySync(module, name, argsList))
    );
  }

  // For blocks: the entry block for a call of erlang:apply/3 with the given terms, with the args
  // loaded into x[0..], or null, with nothing changed, when the function can't pause, doesn't exist,
  // gets too many args or the terms are invalid. For a function that doesn't exist but that a handler
  // answers for, it's the handler's entry (see namedFunctionEntry()). For a port the scheduler has an
  // entry block for (see 10 and 11 in the header), that's the entry. Never raises.
  static applyEntry(module, name, argsList) {
    if (
      !Type.isAtom(module) ||
      !Type.isAtom(name) ||
      Interpreter.applyArgsError(argsList, Interpreter.MAX_APPLY3_ARGS) !== null
    ) {
      return null;
    }

    return namedFunctionEntry(
      module,
      Type.atomToString(name),
      Type.listToArray(argsList),
    );
  }

  // For blocks: the apply() of erlang:apply/2.
  static applyFun(fun, argsList) {
    return (
      Scheduler.applyFunEntry(fun, argsList) ??
      finishPlainCall(Erlang["apply/2"](fun, argsList))
    );
  }

  // For blocks: the applyEntry() of erlang:apply/2.
  static applyFunEntry(fun, argsList) {
    return Type.isProperList(argsList)
      ? Scheduler.funEntry(fun, Type.listToArray(argsList))
      : null;
  }

  // For blocks: the applyFun() of a tail call. The block calls Interpreter.markTailCall() first.
  static applyFunLast(fun, argsList) {
    return (
      enterLast(Scheduler.applyFunEntry(fun, argsList)) ??
      finishPlainCall(Erlang["apply/2"](fun, argsList))
    );
  }

  // For blocks: the apply() of a tail call. The block calls Interpreter.markTailCall() first.
  static applyLast(module, name, argsList) {
    return (
      enterLast(Scheduler.applyEntry(module, name, argsList)) ??
      finishPlainCall(Interpreter.applySync(module, name, argsList))
    );
  }

  // For blocks: asks another slot to run the handler of the op (see RemoteProcesses.askHandlers) with the args,
  // an array of terms, and makes the running process wait for the answer, with next as the block (or label) to
  // run with the answer's term in x[0]. An Erlang error that the handler throws is thrown to the
  // continuations on the stack, and so is the error when an arg can't be written. Any other error fails the
  // process. The block returns what this returns. The caller checks that the slot can have a process (see
  // Threads.canHaveProcess()). Raises in the root process and in a call from JS, which can't wait.
  static ask(slot, op, args, next) {
    return awaitSettled(
      next,
      "wait for an answer from another thread",
      (wake) => postAsk(slot, op, args, wake),
    );
  }

  // Asks another slot like ask(), but doesn't wait, so it also works in code that can't. The current process
  // gets the message {tag, ref, result} once the answer is there, after what the slot has sent it before. The
  // ref can be any term, since it stays in this thread. The result is the answer's term, or false when the
  // handler threw, since the process may wait for the message with no timeout. Nothing is sent when the process
  // has ended by then.
  static askForMessage(slot, op, args, tag, ref) {
    const process = Scheduler.current();

    postAsk(slot, op, args, (takeTerm) => {
      if (!Scheduler.isLive(process)) {
        return;
      }

      let result;

      try {
        result = takeTerm();
      } catch {
        result = Type.boolean(false);
      }

      deliver(process, Type.tuple([tag, ref, result]));
    });
  }

  // Makes the entry block of a port that can ask another slot (see 12 in the header). In code that can't
  // pause the port is given false, so it doesn't ask. It runs with a frame of its own, like in any plain
  // call, and the given one is on the call stack while the process waits for the answer.
  static askingPortEntry(frame, port, arity) {
    return (stack) => {
      const result = port(...state.x.slice(0, arity), canPause());

      return result instanceof RemoteAsk
        ? Scheduler.tracedEntry(frame, () => enterRemoteAsk(stack, result))(
            stack,
          )
        : finishPlainCall(result);
    };
  }

  // For ports that can ask another slot: links the process, which has to be the running one, to the one with
  // the PID like linkPid(), but returns what the port returns to wait until the other slot has made its side.
  // The port's result is then true, or what raiseNoproc() throws when that process has ended, with the link
  // gone. Returns null, with nothing changed, when there's nothing to wait for: the process with the PID
  // lives on the same slot or can't exist, or the two are linked already.
  static askToLink(process, pid, isPriority, raiseNoproc) {
    const homeSlot = Scheduler.remoteSlotOf(pid);
    const key = Type.encodeMapKey(pid);

    if (
      homeSlot === null ||
      !ERTS.threads.canHaveProcess(homeSlot) ||
      process.links?.get(key)?.unlinkId === null
    ) {
      return null;
    }

    setRemoteLink(process, pid, isPriority);

    return Scheduler.remoteAsk(
      homeSlot,
      "link",
      [pid, process.pid],
      (isLinked) => {
        if (Type.isFalse(isLinked)) {
          process.links.delete(key);
          raiseNoproc();
        }

        return isLinked;
      },
    );
  }

  // For blocks: makes the running process wait for the native JS promise, with next as the block (or
  // label) to run with the boxed value in x[0] once it resolves. When it's rejected, the reason is
  // thrown to the continuations on the stack, as the error JsError.wrap() gives for it. So is what the
  // app's JS throws in the promise's own then() or while the value is boxed. The block returns what
  // this returns. Raises in the root process and in a call from JS, which can't wait.
  static awaitPromise(promise, next) {
    return awaitSettled(next, "wait for a promise", (wake) =>
      runAppJs(() =>
        promise.then(
          (value) => wake(() => runAppJs(() => JsInterop.box(value))),
          (error) =>
            wake(() => {
              throw JsError.wrap(error);
            }),
        ),
      ),
    );
  }

  // For blocks: awaitPromise() for a promise of the runtime's own that gives a term, which goes to x[0]
  // as it is. What it's rejected with is thrown as it is too.
  static awaitTerm(promise, next) {
    return awaitSettled(next, "wait for a promise", (wake) =>
      promise.then(
        (term) => wake(() => term),
        (error) =>
          wake(() => {
            throw error;
          }),
      ),
    );
  }

  // The entry block of Task.await/1: makes the process wait for the promise of the task, and returns its
  // boxed value to the continuation on the stack. In code that can't pause, and for a term that isn't a
  // task, the port raises. A task gives its result once, so its promise is dropped here. That's why the
  // code that can't pause is ruled out first: the task can still be awaited elsewhere then.
  static awaitTask(stack) {
    const [task] = state.x;

    if (!canPause() || !Type.isStruct(task, "Task")) {
      return finishPlainCall(Elixir_Task["await/1"](task));
    }

    // TODO: in #3154, await a task made in Elixir too.
    if (!ERTS.isPromiseTask(task)) {
      Interpreter.raiseArgumentError(
        "in the browser, Task.await/1 works only on tasks returned by JS calls for now, not on tasks made in Elixir, like with Task.async/1",
      );
    }

    const promise = ERTS.takePromise(task);

    if (promise === null) {
      Interpreter.raiseArgumentError(
        "the task has no result to wait for: it was awaited already, or it was started before the page was reloaded",
      );
    }

    return Scheduler.awaitPromise(promise, stack.pop());
  }

  // For receive: binds a marker that reserveMarker() gave to the reference (recv_marker_bind).
  static bindMarker(marker, ref) {
    Scheduler.current().mailbox.bindMarker(marker, ref);
  }

  // For JS code: calls the function with the given entry block with the args (a JS array of terms, for
  // a fun followed by its env values) in the current process. Runs it to its end, and returns its
  // result or throws its error.
  static callEntry(entry, args) {
    const process = Scheduler.current();
    const stack = process.stack;
    const base = stack.length;
    const frames = CallStack.frames();
    const framesBase = frames.length;
    const x = state.x;

    const outerStack = state.stack;
    const outerCalling = calling;

    state.stack = stack;
    calling = true;

    try {
      for (let i = 0; i < args.length; ++i) {
        x[i] = args[i];
      }

      // Drops the higher registers other code left behind, so a missing arg is undefined.
      x.length = args.length;

      stack.push(callExit);

      const returned = runBlocks(process, entry, base);

      if (stack.length !== base) {
        const error = new HologramInterpreterError(
          `a block returned ${returned} without ending the call`,
        );

        unwind(process, error, base);

        throw error;
      }

      return x[0];
    } catch (error) {
      // runBlocks() has put the flag back.
      throw HologramBoxedError.settle(error, HologramBoxedError.deferring);
    } finally {
      // Near the JS stack limit the unwinding can overflow too, which leaves entries of the call
      // behind. No function is called before both stacks are cut, since that could overflow as well.
      if (stack.length > base) {
        stack.length = base;
      }

      if (frames.length > framesBase) {
        frames.length = framesBase;
      }

      state.stack = outerStack;

      // It's false already when reset() was called during the call, and stays false then.
      calling = calling && outerCalling;

      // Nothing else uses the registers now, so they don't have to hold the terms.
      if (!running && !calling) {
        x.length = 0;
      }
    }
  }

  // For blocks: ends the block with a call of fun with the args (a JS array of terms). Returns the
  // fun's entry block, with the args and then the fun's env values loaded into x[0..], or makes the
  // plain call when the fun can't pause, and returns the continuation on the stack. A bad call
  // raises.
  static callFun(fun, args) {
    if (!Interpreter.canCallFun(fun, args)) {
      Interpreter.raiseFunCallError(fun, args);
    }

    const lambda = fun.lambda;

    if (
      lambda !== null &&
      lambda !== Interpreter.PENDING_LAMBDA &&
      lambda.entry === undefined
    ) {
      return finishPlainCall(callPlainLambda(fun, args));
    }

    return (
      callableFunEntry(fun, args) ??
      finishPlainCall(Interpreter.callCheckedFunSync(fun, args))
    );
  }

  // For blocks: the callFun() of a tail call, which the BEAM drops the caller's frame on, so the fun
  // runs with that frame hidden. When the fun can't take the args, the BEAM instead keeps that
  // frame, at the call's line, and the BEAM's interpreter also keeps the frame below it, the one the
  // caller returns to. Hologram follows the interpreter, which the ARM JIT differs from here.
  static callFunLast(fun, args) {
    if (!Interpreter.canCallFun(fun, args)) {
      Interpreter.raiseFunCallError(fun, args);
    }

    const entry = enterLast(callableFunEntry(fun, args));

    if (entry !== null) {
      return entry;
    }

    Interpreter.markTailCall();

    return finishPlainCall(Interpreter.callCheckedFunSync(fun, args));
  }

  // Stops the message timer with the given reference, so its message is never sent. Returns the
  // whole milliseconds it had left, or null when the reference has no active timer.
  static cancelTimer(ref) {
    const entry = messageTimers.get(Type.encodeMapKey(ref));

    if (entry === undefined) {
      return null;
    }

    const timeLeft = entry.timer.timeLeft();
    entry.timer.cancel();
    dropMessageTimer(entry);

    return timeLeft;
  }

  // For ports: whether the running code can wait, so whether a receive of its caller can.
  static canWait() {
    return canPause();
  }

  // The number of functions on the live process's stack that can handle the errors of the function they
  // called. The runtime's own one isn't counted. The BEAM counts the active catches instead, so this
  // misses a try of the running function itself, which isn't on the stack, and counts a function with
  // a try also when it made the call outside it.
  static catchLevel(process) {
    return process.stack.filter(
      (entry) =>
        typeof entry === "function" &&
        entry.catches === true &&
        entry !== settleWaitingCall,
    ).length;
  }

  // For receive: drops the current process's marker of the reference, if it has one
  // (recv_marker_clear).
  static clearMarker(ref) {
    Scheduler.current().mailbox.clearMarker(ref);
  }

  // For JS code outside the loop: makes a resident process, which runs nothing until runIn(), and returns
  // it. onDroppedMessage is called with each message it drops (see the header). Raises when isBusy().
  static createResident(onDroppedMessage) {
    if (Scheduler.isBusy()) {
      throw new HologramInterpreterError(
        "can't make a resident process while other code of the scheduler runs",
      );
    }

    const process = createProcess(null, []);
    process.isResident = true;
    process.onDroppedMessage = onDroppedMessage;
    process.status = "idle";
    process.x = null;

    // runIn() puts the exit block there for each turn.
    process.stack.length = 0;

    return process;
  }

  // The running process, or the root process outside the loop.
  static current() {
    return state.process ?? getRootProcess();
  }

  // Puts the message in the mailbox of the live process of this thread with the given PID, whichever slot of
  // the thread the running code acts for. The message is dropped when there is no such process. This is the
  // receiving side of send().
  static deliverTo(pid, message, isPriority) {
    const process = Scheduler.lookup(pid);

    if (process !== null) {
      deliver(process, message, isPriority);
    }
  }

  // Does what sendToAlias() says for an alias of a process of this thread, whichever slot of the thread the
  // running code acts for.
  static deliverToAlias(ref, message, isPriority) {
    const entry = Scheduler.lookupAlias(ref);

    if (entry === null) {
      return;
    }

    const {process, mode, priority} = entry;

    if (mode === "reply") {
      dropAlias(process, Type.encodeMapKey(ref));
    } else if (mode === "reply_demonitor") {
      // The alias goes with the monitor.
      Scheduler.demonitor(process, ref);
    }

    deliver(process, message, isPriority && priority);
  }

  // Takes away the monitor that owner made with the reference ref. Returns whether there was one,
  // false for a monitor that already fired or was taken away, and for a reference of no monitor of
  // owner's. The monitor's alias goes with it, unless its mode is explicit_unalias. One whose DOWN signal is
  // still to be delivered hasn't fired yet, and its signal is dropped.
  static demonitor(owner, ref) {
    const key = Type.encodeMapKey(ref);
    const entry = owner.monitors?.get(key);

    if (entry === undefined) {
      return dropSignals(
        (signal) =>
          signal.kind === "down" &&
          signal.process === owner &&
          signal.entry.key === key,
      );
    }

    owner.monitors.delete(key);
    entry.target?.monitoredBy.delete(key);
    dropMonitorAlias(entry);

    if (entry.remoteNumber !== null) {
      ERTS.threads.remoteProcesses.demonitor({
        from: owner.id,
        key,
        number: entry.remoteNumber,
      });
    }

    return true;
  }

  // For blocks: takes away the running function's call stack frame before a tail call. Does nothing
  // when there is none, as with client stacktraces off.
  static dropFrame() {
    const stack = state.stack;

    if (stack[stack.length - 1] === frameMarker) {
      stack.pop();
      CallStack.pop();
    }
  }

  // For blocks: ends the block with a call of the JS function with the args (a JS array of terms).
  // Returns the function's entry block, with the args loaded into x[0..], or makes the plain call when
  // it can't pause, and returns the continuation on the stack.
  static enterFunction(fun, args) {
    return loadEntry(fun, args) ?? finishPlainCall(fun(...args));
  }

  // Sends an exit signal to a live process from the process with the PID from. kind is "exit" for a
  // signal sent to a PID with erlang:exit/2,3, "signal" for one sent to an alias or with
  // erlang:exit_signal/2,3, and "link" for one that comes through a link. isPriority is whether its
  // 'EXIT' message goes ahead of the ordinary ones. See the header for what a signal does. Throws a
  // ProcessExit when it ends the running process, directly or through links. Called by code that the delivery
  // of other signals runs, it returns before the signal is delivered, and never throws.
  static exitSignal(from, process, reason, kind, isPriority = false) {
    deliverAndStop([{from, process, reason, kind, isPriority}]);
  }

  // Sends an exit signal from the current process to the process of the alias ref, and leaves the alias as it
  // is. isPriority is whether it's sent with the priority option, which counts only when the alias was made
  // with that option too. The signal goes nowhere when the reference is of no alias, or of one that is gone.
  // Like in sendToAlias(), the process's own slot looks the alias up. Throws like exitSignal().
  static exitAlias(ref, reason, isPriority) {
    const {id, pid} = Scheduler.current();
    const homeSlot = Scheduler.remoteSlotOfReference(ref);

    if (homeSlot !== null) {
      sendRemoteExit({from: id, ref, reason, isPriority, slot: homeSlot});
      return;
    }

    const alias = Scheduler.lookupAlias(ref);

    if (alias !== null) {
      Scheduler.exitSignal(
        pid,
        alias.process,
        reason,
        "signal",
        isPriority && alias.priority,
      );
    }
  }

  // Sends an exit signal of the given kind (see exitSignal()) from the current process to the one with the PID,
  // on whichever slot it lives. It goes nowhere when no live process of this client has the PID. Throws like
  // exitSignal().
  static exitPid(pid, reason, kind) {
    const current = Scheduler.current();
    const slot = ownSlot();
    const homeSlot = slotOfPid(pid, slot);

    if (homeSlot !== slot) {
      const number = processNumber(pid);

      if (isAtomNamed(reason, "kill")) {
        ERTS.threads.processStatus.noteKill(number);
      }

      sendRemoteExit({
        from: current.id,
        number,
        reason,
        signalKind: kind,
        slot: homeSlot,
      });

      return;
    }

    const process = Scheduler.lookup(pid);

    if (process !== null) {
      Scheduler.exitSignal(current.pid, process, reason, kind);
    }
  }

  // The entry block of file:format_error/1: calls the format_error/1 of the module in a reason with a
  // line as a block, so it can wait for a message. For any other reason, and in code that can't pause,
  // it calls the port. So it does for a reason of the module file itself, whose text needs no other
  // module.
  static formatFileError(stack) {
    const [reason] = state.x;

    if (
      !canPause() ||
      !Type.isTuple(reason) ||
      Type.tupleSize(reason) !== 3 ||
      isAtomNamed(Type.tupleToArray(reason)[1], "file")
    ) {
      return finishPlainCall(Erlang_File["format_error/1"](reason));
    }

    return Scheduler.tracedEntry(
      FORMAT_FILE_ERROR_FRAME,
      callFormatError,
    )(stack);
  }

  // For blocks: the entry block for a call of fun with the args (a JS array of terms), with the args
  // and then the fun's env values loaded into x[0..], or null, with nothing changed, when the fun
  // can't pause or can't be called with the args. Never raises.
  static funEntry(fun, args) {
    return Interpreter.canCallFun(fun, args)
      ? callableFunEntry(fun, args)
      : null;
  }

  // Ends the wait of the ask with the id, or sends its message. takeTerm() returns the answer's term or throws
  // its error. A process that waits calls it once it runs. Does nothing when the process has ended or reset()
  // dropped the ask.
  static handleAnswer(id, takeTerm) {
    const take = pendingAsks.get(id);

    pendingAsks.delete(id);
    take?.(takeTerm);
  }

  // The handle functions of links, monitors, exit signals and suspends do what a process on another slot asks
  // for, over the channel. number is the one of the process that they act on, and from is the number of the other one.

  // Delivers an exit signal of kind "exit" or "signal" (see exitSignal()) to the process with the number.
  static handleExit(number, from, reason, kind) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));

    if (process !== null) {
      const fromPid = Scheduler.pidFor(from);
      deliverExitSignals([{from: fromPid, process, reason, kind}], null);
    }
  }

  // Delivers an exit signal to the process of the alias ref. isPriority is as in exitAlias().
  static handleAliasExit(ref, from, reason, isPriority) {
    const alias = Scheduler.lookupAlias(ref);

    if (alias !== null) {
      deliverExitSignals(
        [
          {
            from: Scheduler.pidFor(from),
            process: alias.process,
            reason,
            kind: "signal",
            isPriority: isPriority && alias.priority,
          },
        ],
        null,
      );
    }
  }

  // Forgets the monitor with the key on the process with the number.
  static handleDemonitor(number, key) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    process?.monitoredBy?.delete(key);
  }

  // Fires the monitor with the key, which the process with the number made on the process from. Does nothing
  // when the monitor is gone.
  static handleDown(number, from, key, reason) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    const entry = process?.monitors?.get(key);

    if (entry === undefined) {
      return;
    }

    process.monitors.delete(key);
    dropMonitorAlias(entry);

    deliverExitSignals(
      [{from: Scheduler.pidFor(from), process, reason, kind: "down", entry}],
      null,
    );
  }

  // Makes this side of a link. Answers with an exit signal when the process has ended.
  static handleLink(number, from) {
    if (
      !Scheduler.acceptLink(Scheduler.pidFor(number), Scheduler.pidFor(from))
    ) {
      ERTS.threads.remoteProcesses.sendLinkExit({
        from: number,
        reason: Type.atom("noproc"),
        number: from,
      });
    }
  }

  // Delivers the exit signal that a link's other side sends when it ends, and takes the link away. Drops it
  // when the link is gone or is being unlinked, or when the signal is of an earlier link of the two.
  static handleLinkExit(number, from, reason) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    const fromPid = Scheduler.pidFor(from);
    const key = Type.encodeMapKey(fromPid);
    const link = process?.links?.get(key);

    if (
      link === undefined ||
      link.unlinkId !== null ||
      link.relinkedId !== null
    ) {
      return;
    }

    process.links.delete(key);

    deliverExitSignals(
      [
        {
          from: fromPid,
          process,
          reason,
          kind: "link",
          isPriority: link.priority,
        },
      ],
      null,
    );
  }

  // Takes this side of a link away, and answers with the id of the unlink, also when there is no link or no
  // process anymore. A side that is being unlinked itself stays until its own answer comes.
  static handleUnlink(number, from, id) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    const key = Type.encodeMapKey(Scheduler.pidFor(from));

    if (process?.links?.get(key)?.unlinkId === null) {
      process.links.delete(key);
    }

    ERTS.threads.remoteProcesses.answerUnlink(from, number, id);
  }

  // Ends the unlink with the id, which the process with the number made, once the other side has answered.
  static handleUnlinkAnswer(number, from, id) {
    const links = Scheduler.lookup(Scheduler.pidFor(number))?.links;
    const key = Type.encodeMapKey(Scheduler.pidFor(from));
    const link = links?.get(key);

    if (link?.unlinkId === id) {
      links.delete(key);
    } else if (link?.relinkedId === id) {
      link.relinkedId = null;
    }
  }

  // Notes the monitor with the key that the process from has made on the process with the number. Answers with a
  // DOWN when that has ended.
  static handleMonitor(number, from, key) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));

    if (process === null) {
      ERTS.threads.remoteProcesses.sendDown({
        from: number,
        reason: Type.atom("noproc"),
        key,
        number: from,
      });

      return;
    }

    process.monitoredBy ??= new Map();
    process.monitoredBy.set(key, {key, owner: null, ownerNumber: from});
  }

  // Takes the suspends by the process from of the one with the number away. Does nothing when there are none.
  static handleResume(number, from) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));

    if (process?.suspendedBy?.has(from)) {
      dropSuspender(process, from);
    }
  }

  // Forgets the suspends by the process with the number of the process from, which has ended.
  static handleSuspendEnd(number, from) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    process?.suspending?.delete(from);
  }

  // Does to the timers with the given keys what happened to the process on another slot that they send to:
  // "ended", "paused" or "resumed". Skips the ones that are gone.
  static handleTimerEvent(keys, event) {
    // One time for all of them, see Timer.pause().
    const now = performance.now();

    for (const key of keys) {
      const entry = messageTimers.get(key);

      if (entry === undefined) {
        continue;
      }

      switch (event) {
        case "ended":
          entry.timer.cancel();
          messageTimers.delete(key);
          break;

        case "paused":
          entry.timer.pause(now);
          break;

        case "resumed":
          entry.timer.resume(now);
          break;
      }
    }
  }

  // The entry block of erlang:hibernate/3: drops all the running process's calls, the ones that catch
  // errors included, and calls the given function once a message is in the mailbox, which can be at
  // once. The message stays there. The process ends when the function returns. Bad args raise in the
  // caller. In code that can't pause it raises like the port, also when a message is waiting, before
  // anything touches the stack.
  static hibernate(stack) {
    const [module, name, argsList] = state.x;

    if (
      !canPause() ||
      !Type.isAtom(module) ||
      !Type.isAtom(name) ||
      Interpreter.hasTooManyArgs(argsList, Interpreter.MAX_HIBERNATE_ARGS) ||
      !Type.isProperList(argsList)
    ) {
      // The port raises the badarg or the system_limit, or the error that the process can't sleep here.
      return finishPlainCall(Erlang["hibernate/3"](module, name, argsList));
    }

    stack.length = 0;
    stack.push(exitBlock);
    CallStack.reset();

    const process = Scheduler.current();
    const next = () => Scheduler.apply(module, name, argsList);

    // Any message counts, also one before the receive cursor, which can be past the first message (see
    // the header).
    if (process.mailbox.length > 0) {
      return next();
    }

    process.restingCall = CallStack.newFrame("erlang", "hibernate", 3);
    process.hibernating = true;

    return Scheduler.waitForMessage(next);
  }

  // The entry block of erlang:hibernate/0: returns ok once there is a message at the receive cursor,
  // which can be at once. The message stays there for the next receive. It has no frame (see the
  // header). In code that can't pause it raises when it would have to wait.
  static hibernateInPlace(stack) {
    if (Scheduler.peekMessage() !== undefined) {
      state.x[0] = Type.atom("ok");

      return stack.pop();
    }

    const next = Scheduler.waitForMessage(Scheduler.hibernateInPlace);
    Scheduler.current().hibernating = true;

    return next;
  }

  // Puts the standard output devices in the process table, unless they are there already.
  static installDevices() {
    installDevices();
  }

  // Whether the loop runs or a call from JS is in progress, so start(), createResident() and runIn() can't
  // be called. It's always false again in a microtask.
  static isBusy() {
    return running || calling;
  }

  // Whether the process with the PID, for which remoteSlotOf() gives a slot, is alive, as far as this thread
  // knows without asking that slot (see erts/process_status.mjs).
  static isKnownAlive(pid) {
    return ERTS.threads.processStatus.isAlive(processNumber(pid));
  }

  // Whether the PID is of this page load, so of a process that lives, ended or never existed here.
  static isLocalPid(pid) {
    return NodeTable.isLocal(pid.node, pid.segments[2]);
  }

  // Whether the running code is a spawned process's, also in a call from JS made inside it. False for
  // the root process, for a process made by start() and for a resident one.
  static isSpawnedProcessRunning() {
    return state.process !== null && state.process.onEnd === null;
  }

  // Whether the process suspends the target.
  static isSuspending(process, target) {
    return process.suspending !== null && process.suspending.has(target.id);
  }

  // Links process1, the one that makes the link, to process2, both live and on one slot. isPriority is the
  // priority option of process1's side of the link (see the header), which is all that changes when they are
  // linked already. Does nothing for a process and itself, as on the BEAM. Throws when one has ended, since
  // nothing would ever take that link away.
  static link(process1, process2, isPriority = false) {
    assertCanLink(process1);
    assertCanLink(process2);

    if (process1 === process2) {
      return;
    }

    setLink(process1, process2.pid, isPriority);

    if (!process2.links?.has(Type.encodeMapKey(process1.pid))) {
      setLink(process2, process1.pid, false);
    }
  }

  // Links the live process, which makes the link, to the one with the PID, on whichever slot that lives.
  // isPriority is as in link(). Returns false when there is no such process. For one on another slot that isn't
  // known here, and returns true: an exit signal with the reason noproc comes when it has ended (see
  // askToLink() for a process that can wait to hear of it). While an exit signal of the two's last link waits
  // in the list, they still count as linked, and nothing changes.
  static linkPid(process, pid, isPriority = false) {
    const slot = slotOfProcess(process);
    const homeSlot = slotOfPid(pid, slot);

    if (homeSlot === slot) {
      const other = Scheduler.lookup(pid);

      if (other === null) {
        return hasWaitingLinkExit(process, pid);
      }

      Scheduler.link(process, other, isPriority);

      return true;
    }

    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return false;
    }

    if (setRemoteLink(process, pid, isPriority)) {
      ERTS.threads.remoteProcesses.link(processNumber(pid), process.id);
    }

    return true;
  }

  // Whether the process, one of this thread, is alive. Its exitReason doesn't tell, since a process whose
  // on_load function ended it has none while the code loader cleans up (see CodeLoader).
  static isLive(process) {
    return findProcess(process.id) === process;
  }

  // The live process of this thread with the given PID, or null when the PID is of a process that ended,
  // never existed, lives in another thread, or belongs to another node or creation.
  static lookup(pid) {
    const number = processNumber(pid);

    if (number === null) {
      return null;
    }

    if (number > 0 && number < ProcessNumber.FIRST_SPAWNED) {
      installDevices();
    }

    return findProcess(number);
  }

  // The entry {process, mode, priority} of the alias with the reference ref, or null when the
  // reference is of no alias, or of one that is gone.
  static lookupAlias(ref) {
    // A reference of another node or page load is never an alias here, and encoding it would add it
    // to the node table.
    if (!NodeTable.isLocal(ref.node, ref.creation)) {
      return null;
    }

    return processAliases.get(Type.encodeMapKey(ref)) ?? null;
  }

  // The live process of this thread registered under the name (an atom), or null when nobody has it.
  // Starts the server when the name is of one started on demand that doesn't run (see the header).
  static lookupName(name) {
    installDevices();

    const nameText = Type.atomToString(name);
    const process = processNames.get(nameText);

    if (process !== undefined) {
      return process;
    }

    return startOnDemand(nameText);
  }

  // Makes a monitor from owner, a live process, with the reference ref. target is the live process on the
  // same slot it watches, or null when there's nothing to watch, so the monitor never fires. type and item
  // are what the DOWN message names, like the atom process and the target's PID. Does nothing for a
  // process and itself, as on the BEAM. Throws when one has ended, since nothing would ever take
  // that monitor away. The options are the tag, or null for 'DOWN', the mode of the alias to make
  // with the reference, or null for none (see the header), and whether the monitor was made with
  // the priority option. The monitor's entry, in the owner's monitors and the target's monitoredBy,
  // is {ref, owner, target, remoteNumber, type, item, key, tag, priority}, with key the map key of ref, and
  // remoteNumber null but for a monitor on a process of another slot (see monitorPid()).
  static monitor(owner, target, ref, type, item, options = {}) {
    assertCanMonitor(owner);

    if (target !== null) {
      assertCanMonitor(target);
    }

    if (owner === target) {
      return;
    }

    const entry = setMonitor(owner, target, null, ref, type, item, options);

    if (target !== null) {
      target.monitoredBy ??= new Map();
      target.monitoredBy.set(entry.key, entry);
    }
  }

  // Makes a monitor like monitor(), on the process with the PID, on whichever slot that lives. Returns false
  // when there is no such process. For one on another slot that isn't known here, and returns true: the monitor
  // fires with the reason noproc when it has ended.
  static monitorPid(owner, pid, ref, type, item, options = {}) {
    const slot = slotOfProcess(owner);
    const homeSlot = slotOfPid(pid, slot);

    if (homeSlot === slot) {
      const target = Scheduler.lookup(pid);

      if (target === null) {
        return false;
      }

      Scheduler.monitor(owner, target, ref, type, item, options);

      return true;
    }

    if (!ERTS.threads.canHaveProcess(homeSlot)) {
      return false;
    }

    assertCanMonitor(owner);

    const number = processNumber(pid);
    const {key} = setMonitor(owner, null, number, ref, type, item, options);
    ERTS.threads.remoteProcesses.monitor(number, owner.id, key);

    return true;
  }

  // For receive: moves the current process's receive cursor to the next message (loop_rec_end).
  static nextMessage() {
    Scheduler.current().mailbox.next();
  }

  // The entry block of elixir_erl_pass:no_parens_remote/2, which is what the dot operator without
  // parentheses calls for a term that has no such field: calls the function of a module as a block, so
  // it can wait. For any other term, and in code that can't pause, it calls the port.
  static noParensRemote(stack) {
    const [left, right] = state.x;

    if (
      !canPause() ||
      !Type.isAtom(left) ||
      Type.isBoolean(left) ||
      Type.isNil(left)
    ) {
      return finishPlainCall(
        Erlang_Elixir_Erl_Pass["no_parens_remote/2"](left, right),
      );
    }

    return Scheduler.tracedEntry(
      NO_PARENS_REMOTE_FRAME,
      callNoParensRemote,
    )(stack);
  }

  // For receive: the message at the current process's receive cursor, or undefined when the cursor
  // is past the last message (loop_rec).
  static peekMessage() {
    return Scheduler.current().mailbox.peek();
  }

  // The PID of the process with the given number.
  static pidFor(number) {
    const id = number % ProcessNumber.ID_LIMIT;
    const serial = Math.floor(number / ProcessNumber.ID_LIMIT);

    return Type.pid(NodeTable.CLIENT_NODE, [
      id,
      serial,
      NodeTable.clientCreation,
    ]);
  }

  // Makes the entry block of a port that waits: a JS function that takes terms and returns a
  // promise of a term. The process waits for the promise. In code that can't wait it raises an error
  // that names the port, before it calls the port, so the port changes nothing then.
  static portEntry(moduleExName, functionName, arity, port) {
    return (stack) => {
      if (!canPause()) {
        Interpreter.raisePortCantWaitError(moduleExName, functionName, arity);
      }

      // The port runs before the pop, so an error it throws finds the caller's continuation.
      const promise = port(...state.x.slice(0, arity));

      return Scheduler.awaitTerm(promise, stack.pop());
    };
  }

  // Returns the function that sends the message to the live process, one of this thread, for the process of this
  // thread with the PID sender, from the slot of that process. Raises when the message can't be written for
  // another slot. Writing it can run code of the app, which can end the process, so check that it's still live
  // before calling the returned function.
  static prepareSendFor(sender, process, message) {
    const slot = slotOfPid(sender, ownSlot());

    return slotOfProcess(process) === slot
      ? () => deliver(process, message)
      : ERTS.threads.remoteProcesses.prepareSend(process.id, message, slot);
  }

  // The number of live processes: the root process, the standard output devices and the spawned ones.
  static processCount() {
    installDevices();

    return processTable.size + 1;
  }

  // The live processes, as an array ordered by their numbers: the root process, the standard output
  // devices and the spawned ones. The process table can have the devices after a spawned one.
  static processes() {
    installDevices();

    return [getRootProcess(), ...processTable.values()].sort(
      (process1, process2) => process1.id - process2.id,
    );
  }

  // The whole milliseconds the message timer with the given reference has left, or null when the
  // reference has no active timer. 0 when its time has passed and its message isn't sent yet. The time
  // of a paused timer stands still.
  static readTimer(ref) {
    const entry = messageTimers.get(Type.encodeMapKey(ref));
    return entry === undefined ? null : entry.timer.timeLeft();
  }

  // Registers the live process under the name (an atom). The caller has checked that the process has
  // no name and that the name is free.
  static register(name, process) {
    installDevices();

    processNames.set(Type.atomToString(name), process);
    process.registeredName = name;
  }

  // The names of the live processes that have one, as an array of atoms. A web worker has the devices'
  // names too, and else only the ones of its own processes.
  static registeredNames() {
    installDevices();

    return [
      ...(isInWorker() ? ERTS.standardDevices.registeredNames() : []),
      ...Array.from(processNames.values(), (process) => process.registeredName),
    ];
  }

  // For the code loader, whose process can go on after its end: frees what it holds since then, given its
  // own PID object. Tells the heirs of its ETS tables, and throws like exitSignal(), since telling them can
  // run code of the app that sends signals.
  static releaseHeldBy(pid) {
    const signals = [];
    releaseHeldBy(pid, signals);
    deliverAndStop(signals);
  }

  // For receive: takes the message at the current process's receive cursor out of its mailbox and
  // moves the cursor back to the first message (remove_message). Takes nothing out when the cursor is
  // past the last message. Ends the receive, so its timeout is dropped.
  static removeMessage() {
    const process = Scheduler.current();
    dropReceiveTimer(process);
    process.mailbox.remove();
  }

  // For ports that can ask another slot: what one returns to have its entry block do it. The args are those of
  // RemoteAsk. It's here since the code of the ports can't import the class.
  static remoteAsk(slot, op, args, finish = null) {
    return new RemoteAsk(slot, op, args, finish);
  }

  // The slot that the process with the PID lives on, when that isn't the one the running code acts for. Null
  // when it is, and for a PID that is no process's here, so lookup() tells all there is to know then.
  // For a slot that isn't null, lookup() can't: it finds the processes of every slot that this thread stands
  // in for, also while a signal to one is still on its way.
  static remoteSlotOf(pid) {
    const slot = ownSlot();
    const pidSlot = slotOfPid(pid, slot);

    return pidSlot === slot ? null : pidSlot;
  }

  // The slot that made the reference, when that isn't the one the running code acts for. That slot has the alias
  // or the message timer of the reference, if there is one. Null when it's the acting one, and for a
  // reference that wasn't made here.
  static remoteSlotOfReference(ref) {
    if (ERTS.threads === null || !NodeTable.isLocal(ref.node, ref.creation)) {
      return null;
    }

    const slot = ERTS.referenceSlot(ref);

    return slot === ownSlot() ? null : slot;
  }

  // The entry block of String.replace/3: with a function as the replacement, goes on in the compiled
  // String.replace/4, which calls it as a block, so it can wait for a message. With any other
  // replacement, and in code that can't pause, it calls the port. Like the port, it leaves no frame of
  // String.replace/3 under the one of String.replace/4.
  static replaceString() {
    const [subject, pattern, replacement] = state.x;

    // The port raises for a subject that isn't a binary.
    const entry =
      canPause() &&
      Type.isBinary(subject) &&
      Type.isAnonymousFunction(replacement)
        ? loadEntry(Elixir_String["replace/4"], [
            subject,
            pattern,
            replacement,
            Type.list(),
          ])
        : null;

    return (
      entry ??
      finishPlainCall(Elixir_String["replace/3"](subject, pattern, replacement))
    );
  }

  // Has another slot, which can have a process, do what the op names (see RemoteProcesses.requestHandlers), and
  // send the current process a message with the reference and the result. The caller waits for the message in
  // a receive. In code that can't wait, this raises what the receive would, with nothing done yet.
  static request(slot, op, ref, args) {
    if (!canPause()) {
      raiseCantPause("wait for a message");
    }

    ERTS.threads.remoteProcesses.request(
      slot,
      {args: args, from: Scheduler.current().id, op: op, ref: ref},
      ownSlot(),
    );
  }

  // Has another slot, which can have a process, cancel or read its message timer with the given reference, and
  // send the result to the current process as the message that erlang:cancel_timer/2 or erlang:read_timer/2
  // gives with {async, true}. With hasInfo false it sends nothing.
  static requestTimer(slot, ref, isCancel, hasInfo) {
    ERTS.threads.remoteProcesses.requestTimer(
      slot,
      ref,
      {from: Scheduler.current().id, hasInfo: hasInfo, isCancel: isCancel},
      ownSlot(),
    );
  }

  // For receive: marks the end of the current process's mailbox, before a reference is made. Returns the
  // marker, or null when the mailbox is empty (recv_marker_reserve).
  static reserveMarker() {
    return Scheduler.current().mailbox.reserveMarker();
  }

  static reset() {
    for (const process of processTable.values()) {
      dropTimers(process);
      process.awaiting = null;

      // Their channels can be closed by the time the process ends.
      process.remoteTimers = null;

      const homeSlot = slotOfProcess(process);

      process.links?.forEach(({pid}, key, links) => {
        if (slotOfPid(pid, homeSlot) !== homeSlot) {
          links.delete(key);
        }
      });

      process.monitors?.forEach(({remoteNumber}, key, monitors) => {
        if (remoteNumber !== null) {
          monitors.delete(key);
        }
      });

      process.monitoredBy?.forEach(({owner}, key, monitoredBy) => {
        if (owner === null) {
          monitoredBy.delete(key);
        }
      });

      // Neither may be left without the other. So the end of a process whose block called this doesn't
      // queue one from before, and an exit signal can still end a suspended one.
      process.suspending = null;
      process.suspendedBy = null;
    }

    // The ones left are to the root process and to names.
    for (const entry of messageTimers.values()) {
      entry.timer.cancel();
    }

    messageTimers.clear();
    pendingAsks.clear();
    processTable.clear();
    processNames.clear();
    hasDevices = false;
    processAliases.clear();
    ProcessNumber.reset();
    rootProcess = null;
    onDemandProcesses.clear();
    queue.length = 0;
    queueHead = 0;
    running = false;
    calling = false;
    drainScheduled = false;
    droppedMessages.length = 0;
    droppedMessagesHead = 0;

    // A delivery that called this has nothing left to deliver, and a later signal starts a new one.
    if (activeSignals !== null) {
      activeSignals.length = 0;
      activeSignals = null;
    }

    if (turnChannel !== null) {
      turnChannel.port1.onmessage = null;
      turnChannel.port1.close();
      turnChannel = null;
      turnEndPosted = false;
    }

    state.process = null;
    state.stack = null;
    state.x.length = 0;
    ERTS.etsTables.reset();
    ERTS.systemFlags.releaseAllHeld();
    ERTS.globalNames.reset();
    ProcessDictionary.clear();
  }

  // The origin of a process the running code spawns, null when it has none.
  static originForSpawn() {
    const origin = Scheduler.current().origin;

    // Only the root process has none set.
    return origin === undefined ? (ERTS.pageOrigin?.() ?? null) : origin;
  }

  // For blocks: makes the running process wait, with next as the block (or label) to run when it's
  // resumed. The block returns what this returns. Raises in the root process and in a call from JS,
  // which can't pause.
  static pause(next) {
    if (!canPause()) {
      raiseCantPause("pause");
    }

    const process = state.process;
    process.status = "waiting";
    process.next = next;

    return null;
  }

  // For receive: moves the current process's receive cursor back to the first message (timeout).
  // Ends the receive, so its timeout is dropped.
  static resetReceive() {
    const process = Scheduler.current();
    dropReceiveTimer(process);
    process.mailbox.reset();
  }

  // Makes a waiting process runnable again, with values to load into x[0..] when it runs. Ends a
  // wait for a message, a promise or an answer too, so none wakes the process a second time. The timer of a
  // receive with a timeout stays, since the receive isn't over.
  static resume(process, values = []) {
    if (process.status !== "waiting") {
      throw new HologramInterpreterError(
        `can't resume a process that is ${process.status}, not waiting`,
      );
    }

    process.status = "runnable";
    process.waitingForMessage = false;
    process.awaiting = null;
    process.timeoutNext = null;
    process.x = values.slice();
    enqueue(process);
  }

  // The root process of this thread.
  static rootProcess() {
    return getRootProcess();
  }

  // Runs the queued processes until none is left, or until the limit of this turn of the event loop has
  // passed (see the header). A call made while the loop already runs, from JS that a block calls,
  // returns at once: the running loop takes whatever got queued. So does one made during a callEntry()
  // outside the loop: the run() that is scheduled takes whatever got queued.
  static run() {
    if (Scheduler.isBusy()) {
      return;
    }

    const hasLimit = ERTS.threads !== null;

    if (hasLimit && !turnEndPosted) {
      startTurn();
    }

    running = true;
    drainScheduled = false;

    try {
      while (queueHead < queue.length) {
        const process = takeFromQueue();

        // A block can resume its own process and then throw or end it, which leaves a finished
        // process in the queue. A suspended process is queued again when its last suspend is gone.
        if (process.status !== "runnable" || process.suspendedBy !== null) {
          continue;
        }

        runProcess(process);

        // endLoop() leaves the processes still queued to the message that ends the turn.
        if (hasLimit && performance.now() >= turnDeadline) {
          break;
        }
      }
    } finally {
      endLoop();
    }
  }

  // For JS code outside the loop: runs the JS function with the args (a JS array of terms) as the next turn
  // of an idle resident process. Everything else is as in start(), but a turn that returns leaves the
  // process idle, and one given to a suspended process returns a promise. Raises when isBusy() and when
  // the process isn't idle, so also when it has ended.
  static runIn(process, fun, args, opts = {}) {
    if (Scheduler.isBusy()) {
      throw new HologramInterpreterError(
        "can't run a function in a process while other code of the scheduler runs",
      );
    }

    if (process.status !== "idle") {
      throw new HologramInterpreterError(
        `can't run a function in a process that is ${process.status}, not idle`,
      );
    }

    const {block, values} = callBlock(fun, args);
    process.next = block;
    process.x = values.slice();
    process.status = "runnable";
    process.stack.push(exitBlock);

    return runForCaller(process, opts);
  }

  // Sends the message to the process with the given PID, on whichever slot it lives. The message is
  // dropped when no live process of this client has the PID, the way the BEAM drops a message sent to a
  // dead process. isPriority is whether it goes ahead of the ordinary messages. Raises when the process
  // lives on another slot and the message can't be written for it.
  static send(pid, message, isPriority = false) {
    sendFrom(ownSlot(), pid, message, isPriority);
  }

  // Sends the message that wrap() makes of the term to the live process, one of this thread, for the process of
  // this thread with the PID sender, which can have ended. So it goes from the slot of that process, after what
  // the process sent itself. It's for code that can't raise: when the message can't be written for another
  // slot, a text goes in place of the term (see RemoteProcesses.sendAnyway()).
  static sendAnywayFor(sender, process, term, wrap) {
    const slot = slotOfPid(sender, ownSlot());

    if (slotOfProcess(process) === slot) {
      deliver(process, wrap(term));
    } else {
      ERTS.threads.remoteProcesses.sendAnyway(process.id, term, wrap, slot);
    }
  }

  // Sends the message to the process with the alias ref, and takes a reply alias away, or a
  // reply_demonitor one along with its monitor. The message is dropped when the reference is of no
  // alias, or of one that is gone. isPriority is whether it's sent with the priority option, which
  // puts it ahead of the ordinary messages only when the alias was made with that option too. The
  // process's own slot does all this, so for a process on another one the message is only sent there, and
  // raises when it can't be written.
  static sendToAlias(ref, message, isPriority = false) {
    const homeSlot = Scheduler.remoteSlotOfReference(ref);

    if (homeSlot !== null) {
      ERTS.threads.remoteProcesses.sendToAlias(
        homeSlot,
        ref,
        message,
        isPriority,
        ownSlot(),
      );

      return;
    }

    Scheduler.deliverToAlias(ref, message, isPriority);
  }

  // Sends the message to the process registered under the name (an atom) and returns true, or returns
  // false when nobody has the name.
  static sendToName(name, message) {
    return sendToNameFrom(ownSlot(), name, message);
  }

  // Makes the PID the group leader of the process with the given one, which lives on this thread if it lives.
  // Returns whether it does.
  static setGroupLeader(pid, groupLeader) {
    const process = Scheduler.lookup(pid);

    if (process === null) {
      return false;
    }

    process.groupLeader = groupLeader;

    return true;
  }

  // Sets the flag of the process with the PID, which lives on this thread if it lives, and returns the old value.
  // Returns badtype when it doesn't live, and badarg for a bad value or a flag other than save_calls, the only
  // one that another process can set. These are the results of erts_internal:process_flag/3.
  static setProcessFlag(pid, flag, value) {
    const process = Scheduler.lookup(pid);

    if (process === null) {
      return Type.atom("badtype");
    }

    const isValid =
      Type.isAtom(flag) &&
      Type.atomToString(flag) === "save_calls" &&
      Type.isInteger(value) &&
      Type.integerToBigInt(value) >= 0n &&
      Type.integerToBigInt(value) <= 10_000n;

    if (!isValid) {
      return Type.atom("badarg");
    }

    const oldValue = process.flags?.get("save_calls") ?? Type.integer(0);

    process.flags ??= new Map();
    process.flags.set("save_calls", value);

    return oldValue;
  }

  // Starts a process that runs entry with args in x[0..], and returns it. Its parent is the current
  // process, and its initial call is the one of a process spawned with a fun.
  static spawn(entry, args) {
    const process = createProcess(entry, args);
    enqueue(process);

    return process;
  }

  // The call stack frames, with no location, of the compiled functions whose continuations are on the
  // process's stack, innermost first. It tells what a process is in when client stacktraces are off. What
  // isn't compiled code, like a port or a part of the runtime, isn't there. The first one of a running
  // process is null, since the function that runs isn't on its stack. Empty when the stack has none.
  static stackFrames(process) {
    const frames = [];

    process.stack.forEach((entry, index) => {
      if (typeof entry !== "function") {
        return;
      }

      if (entry.frame !== undefined) {
        frames.push(entry.frame);
      } else if (entry.members !== undefined) {
        // The functions of a group share one JS function, and each has the labels from its first one in
        // the list up to the next one's. The label to go on at is above the function, or it's the next
        // block when the process waits in the function itself.
        const label = process.stack[index + 1] ?? process.next;

        const [, fun] = entry.members
          .filter(([firstLabel]) => firstLabel <= label)
          .at(-1);

        frames.push(fun.frame);
      }
    });

    if (frames.length > 0 && process.status === "running") {
      frames.push(null);
    }

    return frames.reverse();
  }

  // Starts a process that runs what the entry describes (see the header), and returns its PID. Its
  // parent is the current process.
  //
  // - flags: a map of process flags by their names, which go over the defaults, or null for none.
  // - link: null, or {isPriority} to link the two, with the option for the parent's side.
  // - monitor: null, or {ref, options} for a monitor of the parent's, with the options of monitor().
  //
  // The link and the monitor are in place before the process runs.
  //
  // With the worker pool, the process runs on the slot that Threads.takeSpawnSlot() gives, or here when the
  // entry can't be written for another thread.
  static spawnDescribed(
    entry,
    {flags = null, link = null, monitor = null} = {},
  ) {
    const parent = Scheduler.current();
    const fields = spawnFields();

    if (flags !== null) {
      fields.flags = new Map([...(fields.flags ?? []), ...flags]);
    }

    const threads = ERTS.threads;

    if (threads !== null) {
      const slot = threads.takeSpawnSlot();

      if (link !== null) {
        assertCanLink(parent);
      }

      if (monitor !== null) {
        assertCanMonitor(parent);
      }

      const remotePid =
        slot === slotOfProcess(parent)
          ? null
          : threads.remoteProcesses.spawn(slot, entry, {
              ...fields,
              isLinked: link !== null,
              monitorKey:
                monitor === null ? null : Type.encodeMapKey(monitor.ref),
              parentNumber: parent.id,
            });

      if (remotePid !== null) {
        if (link !== null) {
          setLink(parent, remotePid, link.isPriority);
        }

        if (monitor !== null) {
          setMonitor(
            parent,
            null,
            processNumber(remotePid),
            monitor.ref,
            Type.atom("process"),
            remotePid,
            monitor.options,
          );
        }

        return remotePid;
      }
    }

    const process = Scheduler.startDescribed(entry, fields);

    if (link !== null) {
      Scheduler.link(parent, process, link.isPriority);
    }

    if (monitor !== null) {
      Scheduler.monitor(
        parent,
        process,
        monitor.ref,
        Type.atom("process"),
        process.pid,
        monitor.options,
      );
    }

    return process.pid;
  }

  // For JS code outside the loop: runs the JS function with the args (a JS array of terms) in a
  // process of its own. Returns its result or throws its error when the process ends before it first
  // pauses, and otherwise returns a promise of them. The function mustn't be an async one, since the
  // promise it returns would count as its result, which ends the process. The options are origin, the
  // page and the user the process works for, by default the one a process spawned here has, and
  // switchIn and switchOut, which the header describes. Raises when isBusy().
  static start(fun, args, opts = {}) {
    if (Scheduler.isBusy()) {
      throw new HologramInterpreterError(
        "can't start a process while other code of the scheduler runs",
      );
    }

    const {block, values} = callBlock(fun, args);

    return runForCaller(createProcess(block, values), opts);
  }

  // Starts a process that runs the described entry (see spawnDescribed()), with the given fields (see
  // createProcess()) but the initial call, which the entry gives, and returns it. Here for the processes
  // that other threads spawn on this one too.
  static startDescribed(entry, fields) {
    // On the BEAM a new process mostly runs its fun already when the caller goes on. Here it first runs
    // later, so one that starts with a fun of a loaded version runs the version's code from the start. This
    // comes before the process is made, so an error leaves no process that never runs.
    const marker = Scheduler.startMarker?.(entry);

    const process = createProcess(describedBlock(entry), [], {
      ...fields,
      initialCall: describedCall(entry),
    });

    if (marker !== undefined) {
      process.stack.push(marker);
    }

    enqueue(process);

    return process;
  }

  // Sets a message timer: sends the message to dest, a local PID or an atom (a name), once the
  // deadline has passed. The deadline is in performance.now() milliseconds, and ref is the reference
  // readTimer() and cancelTimer() find the timer by. No timer is set for a process that isn't alive. One
  // for a suspended process starts paused. One for a process on another slot is dropped or paused as soon
  // as that slot says so. Raises, with no timer set, when the message can't be written for that slot.
  static startTimer(ref, dest, message, deadline) {
    const slot = ownSlot();
    const isName = Type.isAtom(dest);
    const homeSlot = isName ? slot : slotOfPid(dest, slot);
    const isRemote = homeSlot !== slot;
    const process = isName || isRemote ? null : Scheduler.lookup(dest);

    const entry = {
      timer: null,
      process: process,
      key: Type.encodeMapKey(ref),
      slot: slot,
      remoteNumber: isRemote ? processNumber(dest) : null,
    };

    let send;

    if (isName) {
      // The message is dropped when nobody has the name by then. One that can't be written for the slot of the
      // name's process raises then, as an uncaught error.
      send = () => sendToNameFrom(slot, dest, message);
    } else if (isRemote) {
      send = ERTS.threads.remoteProcesses.watchTimer(
        entry.remoteNumber,
        entry.key,
        message,
        slot,
      );
    } else if (process !== null) {
      send = () => deliver(process, message);
    } else {
      send = null;
    }

    if (send === null) {
      return;
    }

    entry.timer = new Timer(deadline, () => {
      dropMessageTimer(entry);
      send();
    });

    messageTimers.set(entry.key, entry);

    if (process !== null) {
      process.timers ??= new Set();
      process.timers.add(entry);

      if (process.suspendedBy !== null) {
        entry.timer.pause();
      }
    }
  }

  // Ends a resident process with the reason term, whether it traps exits or not. The processes linked to it
  // and the monitors on it get the reason. When it's in a turn, it ends once the turn is over, with the
  // reason of the first call, and the turn's caller still gets its result. Does nothing when the process
  // has ended. Throws a ProcessExit when the end of an idle one ends the running process through links.
  // Called by code that the delivery of other signals runs, it returns before the processes linked to an idle
  // one and the monitors on it get the reason, and never throws.
  static stopResident(process, reason) {
    if (process.exitReason !== null) {
      return;
    }

    if (process.status !== "idle") {
      process.stopReason ??= reason;
      return;
    }

    const ownReason = endProcess(process, "exited", reason);

    if (ownReason !== null) {
      throw new ProcessExit(ownReason);
    }
  }

  // Makes the process suspend the target, which is on the same slot, once more (see the header). The target has
  // to be another process, which is up to the caller. Throws when one has ended, since nothing would ever take
  // that suspend away.
  static suspend(process, target) {
    assertCanSuspend(process);
    assertCanSuspend(target);

    countSuspend(process, target.id, true);
    addSuspender(target, process.id);
  }

  // Makes the current process suspend the one with the PID, which lives on the given other slot, once more (see
  // the header). The slot must be one that can have a process. The options are the ones of
  // erlang:suspend_process/2, with the tag of the asynchronous option or null as replyTag. Returns what
  // erts_internal:suspend_process/2 returns: a boolean, or the reference of the message {Ref, Result} that the
  // caller has to wait for, whose result is true, or badarg when the process has ended. In code that can't wait
  // it raises in place of such a reference, with nothing done.
  static suspendRemote(slot, pid, {isAsync, isUnlessSuspending, replyTag}) {
    const process = Scheduler.current();
    assertCanSuspend(process);

    const number = processNumber(pid);
    const knownEntry = process.suspending?.get(number);
    const isConfirmed = knownEntry?.isConfirmed ?? false;
    const isSuspend = knownEntry === undefined || !isUnlessSuspending;
    const isWaiting = isSuspend && !isAsync && !isConfirmed;

    if (isWaiting && !canPause()) {
      raiseCantPause("wait for a message");
    }

    const ref = isWaiting ? ERTS.uniqueReference() : null;

    // Sends the caller the message, if it's to get one. The tag can be any term, so it stays in this thread.
    const reply = (isSuspended) => {
      const success = Type.atom(isWaiting ? "true" : "suspended");
      const tag = ref ?? replyTag;

      if (tag !== null) {
        deliver(
          process,
          Type.tuple([tag, isSuspended ? success : Type.atom("badarg")]),
        );
      }
    };

    if (isSuspend) {
      countSuspend(process, number, false);
    }

    if (isConfirmed) {
      reply(true);
    } else if (isSuspend || replyTag !== null) {
      const entry = process.suspending.get(number);

      const askId = postAsk(slot, "suspend", [pid, process.pid], (takeTerm) => {
        if (!Scheduler.isLive(process)) {
          return;
        }

        const isSuspended = isTrueAnswer(takeTerm);

        // Not for an entry made since, which has an ask of its own.
        if (process.suspending?.get(number) === entry) {
          if (isSuspended) {
            entry.isConfirmed = true;
          } else if (entry.lastAskId === askId) {
            process.suspending.delete(number);
          } else if (isSuspend && entry.count > 1) {
            --entry.count;
          }
        }

        reply(isSuspended);
      });

      entry.lastAskId = askId;
    }

    return ref ?? Type.boolean(isSuspend);
  }

  // Takes the first message for which matches() is true out of the live process's mailbox, like a
  // receive on the reference with timeout 0. Returns whether there was one. It starts at the marker of
  // the reference, or at the receive cursor when there's no marker, and moves the cursor back to the
  // first message in both cases. A message taken out also ends the timeout of the receive whose fun
  // made the call (see prim_eval:'receive'/2), so its time counts from its next wait, as on the BEAM.
  static takeMessage(process, matches, ref) {
    const isTaken = process.mailbox.take(matches, ref);

    if (isTaken) {
      dropReceiveTimer(process);
    }

    return isTaken;
  }

  // Whether the live process can get a priority message: it has an alias, a link or a monitor made with
  // the priority option. A link that is being unlinked doesn't count, since its exit signals are dropped.
  static takesPriorityMessages(process) {
    const aliases = [...(process.aliases ?? [])].map((key) =>
      processAliases.get(key),
    );

    const links = [...(process.links?.values() ?? [])].filter(
      ({unlinkId}) => unlinkId === null,
    );

    return [...aliases, ...links, ...(process.monitors?.values() ?? [])].some(
      ({priority}) => priority,
    );
  }

  // Returns the entry block of a compiled function for client stacktraces: it puts a copy of the
  // frame on the call stack until the function returns, makes a tail call or throws, and goes on in
  // the given block. With client stacktraces off at the call, it only goes on in the block. See
  // Interpreter.definePausableFunction().
  static tracedEntry(frame, block) {
    return (stack) => {
      if (globalThis.Hologram.config.stacktraces) {
        // A copy, since each call has its own line and hidden flag.
        CallStack.push({...frame});
        stack.push(frameMarker);
      }

      return block(stack);
    };
  }

  // Takes away the alias ref of the process. Returns whether the process had it, false for an alias
  // of another process, which stays.
  static unalias(process, ref) {
    if (Scheduler.lookupAlias(ref)?.process !== process) {
      return false;
    }

    dropAlias(process, Type.encodeMapKey(ref));

    return true;
  }

  // The entry block of error_handler:undefined_function/3: enters the function when the page has it and
  // it's exported, or else the module's $handle_undefined_function/2, as a block, so it can wait. When
  // neither is there or can pause, it calls the port. Like the port, it never asks the process's own
  // error handler, which can be what called it, and leaves no frame of its own.
  static undefinedFunction() {
    const [module, name, argsList] = state.x;
    let entry = null;

    if (
      Type.isAtom(module) &&
      Type.isAtom(name) &&
      Type.isProperList(argsList)
    ) {
      const moduleProxy = Interpreter.moduleProxy(module);
      const nameText = Type.atomToString(name);
      const args = Type.listToArray(argsList);

      if (
        moduleProxy !== undefined &&
        !Interpreter.isUnexported(moduleProxy, `${nameText}/${args.length}`)
      ) {
        entry = Scheduler.applyEntry(module, name, argsList);
      } else {
        const call = Interpreter.defaultUndefinedFunctionCall(
          module,
          nameText,
          args,
        );

        entry = call === null ? null : loadEntry(...call);
      }
    }

    return (
      entry ??
      finishPlainCall(
        Erlang_Error_Handler["undefined_function/3"](module, name, argsList),
      )
    );
  }

  // The entry block of error_handler:undefined_lambda/3: enters the fun as a block, so it can wait. When
  // the page doesn't hold the fun's code, or the fun can't pause or be called, it calls the port. Like
  // the port, it never asks the process's own error handler about the fun, only about the function that a
  // capture names when that one is missing, and it leaves no frame of its own.
  static undefinedLambda() {
    const [module, fun, argsList] = state.x;

    const entry =
      Type.isAtom(module) &&
      Interpreter.moduleProxy(module) !== undefined &&
      !Interpreter.isMissingLambda(fun, argsList)
        ? Scheduler.applyFunEntry(fun, argsList)
        : null;

    return (
      entry ??
      finishPlainCall(
        Erlang_Error_Handler["undefined_lambda/3"](module, fun, argsList),
      )
    );
  }

  // Takes the link between two processes of one slot away. Does nothing when they aren't linked.
  static unlink(process1, process2) {
    process1.links?.delete(Type.encodeMapKey(process2.pid));
    process2.links?.delete(Type.encodeMapKey(process1.pid));
  }

  // Takes the link of the process to the one with the PID away, on whichever slot that lives. An exit signal
  // of the link that isn't delivered yet is dropped.
  static unlinkPid(process, pid) {
    dropSignals((signal) => isLinkExit(signal, process, pid));

    const slot = slotOfProcess(process);
    const homeSlot = slotOfPid(pid, slot);

    if (homeSlot !== slot) {
      const link = process.links?.get(Type.encodeMapKey(pid));

      if (link?.unlinkId === null) {
        link.unlinkId = ++lastUnlinkId;

        ERTS.threads.remoteProcesses.unlink(
          processNumber(pid),
          process.id,
          link.unlinkId,
        );
      }

      return;
    }

    const other = Scheduler.lookup(pid);

    if (other !== null) {
      Scheduler.unlink(process, other);
    }
  }

  // Frees the name (an atom). Returns whether a process had it.
  static unregister(name) {
    installDevices();

    const process = processNames.get(Type.atomToString(name));

    if (process === undefined) {
      return false;
    }

    dropName(process);

    return true;
  }

  // Takes away one of the process's suspends of the target, which is on the same slot and goes on when no process
  // suspends it any more. Returns whether there was one.
  static unsuspend(process, target) {
    if (!Scheduler.isSuspending(process, target)) {
      return false;
    }

    if (uncountSuspend(process, target.id)) {
      dropSuspender(target, process.id);
    }

    return true;
  }

  // Takes away one of the live process's suspends of the one with the PID like unsuspend(), on whichever slot
  // that lives.
  static unsuspendPid(process, pid) {
    const slot = slotOfProcess(process);

    if (slotOfPid(pid, slot) === slot) {
      const target = Scheduler.lookup(pid);

      return target !== null && Scheduler.unsuspend(process, target);
    }

    const number = processNumber(pid);

    if (!process.suspending?.has(number)) {
      return false;
    }

    if (uncountSuspend(process, number)) {
      ERTS.threads.remoteProcesses.resume({
        from: process.id,
        number: number,
      });
    }

    return true;
  }

  // Undoes watchTimer().
  static unwatchTimer(number, key) {
    Scheduler.lookup(Scheduler.pidFor(number))?.remoteTimers?.delete(key);
  }

  // For receive: moves the current process's receive cursor to the marker of the reference, so that the
  // receive looks only at the messages newer than that. Does nothing without a marker (recv_marker_use).
  static useMarker(ref) {
    Scheduler.current().mailbox.useMarker(ref);
  }

  // For receive: makes the running process wait for a new message, with next as the block (or label)
  // to run when one arrives. The block returns what this returns. The receive cursor stays where it
  // is, so the receive looks only at the messages that arrive from now on. Raises in the root process
  // and in a call from JS, which can't wait, and ends the receive then.
  //
  // timeout is how long the receive can wait, in milliseconds, and timeoutNext is the block (or
  // label) to run when that time has passed. The time counts from the receive's first wait, so timeout
  // is ignored on the later ones. A receive with timeout 0 never waits, so it never raises.
  static waitForMessage(next, timeout = Infinity, timeoutNext = null) {
    const process = Scheduler.current();

    if (timeout === 0 && process.receiveTimer === null) {
      return timeoutNext;
    }

    if (!canPause()) {
      // The process may live on, and its next receive has to start at the first message.
      Scheduler.resetReceive();
      raiseCantPause("wait for a message");
    }

    if (process.receiveTimer !== null) {
      if (process.receiveTimer.timeLeft() === 0) {
        return timeoutNext;
      }
    } else if (timeout !== Infinity) {
      process.receiveTimer = new Timer(performance.now() + timeout, () =>
        handleReceiveTimeout(process),
      );
    }

    process.waitingForMessage = true;
    process.timeoutNext = timeoutNext;

    return Scheduler.pause(next);
  }

  // The block of a step of a port, for the enter of a WaitingCall. The step stands for a function of its
  // own on the server, so the given frame is on the call stack while it runs. callable does the step,
  // and may return a WaitingCall. The result goes to the finish of the WaitingCall the step is for.
  static waitingStep(frame, callable) {
    return Scheduler.tracedEntry(frame, (stack) =>
      finishWaitingPort(stack, callable()),
    );
  }

  // Notes that a timer on another slot, with the given key there, sends to the process with the number, so
  // that the timer hears what happens to the process.
  static watchTimer(number, key, timerSlot) {
    const process = Scheduler.lookup(Scheduler.pidFor(number));
    const {remoteProcesses} = ERTS.threads;
    const homeSlot = ProcessNumber.homeSlot(number);

    if (process === null) {
      remoteProcesses.tellTimers(timerSlot, [key], "ended", homeSlot);
      return;
    }

    process.remoteTimers ??= new Map();
    process.remoteTimers.set(key, timerSlot);

    if (process.suspendedBy !== null) {
      remoteProcesses.tellTimers(timerSlot, [key], "paused", homeSlot);
    }
  }

  // The PID registered under the name (an atom), or null when nobody has it. A web worker finds the
  // devices by their fixed PIDs (see the header), and else only its own processes.
  static whereis(name) {
    return Scheduler.lookupName(name)?.pid ?? pageDevicePid(name);
  }

  // Calls callable and returns its result. The current process has the given origin, which can be null,
  // during the call, and so do the processes spawned in it. A nested call sets its own. callable can't
  // pause.
  static withOrigin(origin, callable) {
    const process = Scheduler.current();
    const outerOrigin = process.origin;
    process.origin = origin;

    try {
      return callable();
    } finally {
      process.origin = outerOrigin;
    }
  }

  // The entry block of erlang:yield/0: puts the running process behind the ones that are ready to
  // run, and returns true to the continuation on the stack when its turn comes again. In code that
  // can't pause it returns true at once, like the port.
  static yield(stack) {
    if (!canPause()) {
      return finishPlainCall(Erlang["yield/0"]());
    }

    Scheduler.pause(stack.pop());
    Scheduler.resume(state.process, [Type.boolean(true)]);

    return null;
  }

  // The entry block of erlang:yield/0 for a call through a fun or an apply: Scheduler.yield with a frame
  // of its own (see 10 in the header). Its continuation is pushed with a label, as only a function under
  // its label stays on the stack while the process is out of its turn.
  static yieldWithFrame(stack) {
    if (!canPause()) {
      return Scheduler.yield(stack);
    }

    return Scheduler.tracedEntry(YIELD_FRAME, () => {
      stack.push(finishYield, 0);
      return Scheduler.yield;
    })(stack);
  }
}
