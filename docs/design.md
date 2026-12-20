# Larder's design

Larder is a data store that speaks Redis's protocol, written in Snello, and the library it is built from. It is two things in one module:

- **a server you run**, `larder`, which any Redis client and `redis-benchmark` talk to;
- **a library a Snello programmer imports**: `larder`, the protocol and a framework for writing servers that speak it, and `larder/store`, the keyspace the server keeps, which a program can embed without the network.

This document says what each part is and why it is shaped as it is. The code follows it; where the two disagree, the disagreement is reported and one of them is fixed.

## The module

```
larder/                module larder
  *.snello             package larder: the protocol and the server framework
  store/               package larder/store: the keyspace
  cmd/larder/          the server, built with make build
  docs/design.md
```

Another module imports the packages as `"larder"` and `"larder/store"`; inside the module, as Snello names a package in its own module, the store is `"store"`.

| File of `larder` | What it holds |
|---|---|
| `larder.snello` | the package's comment, `Failure` and `FailureKind` |
| `command.snello` | `Command`, `Commands`, `Kind` and their iterators: commands as views of the bytes they were read from |
| `parse.snello` | `Parse`, `ReadNextCommand` and the parser of a batch |
| `value.snello` | `Value`, `Type`, `ReadNextValue`: any RESP value read in place |
| `append.snello` | the `Append` functions, each reply written at the end of a byte slice |
| `marshal.snello` | `AppendAny`, its marker types and `Marshaler` |
| `float.snello` | a double written as Redis writes one, for `AppendBulkFloat` and `AppendAny` |
| `writer.snello` | `ReplyWriter`, every `Write` method once, and `Writer` |
| `reader.snello` | `Reader`, and the read buffer a connection shares with it |
| `conn.snello` | `Conn`, `DetachedConn` |
| `server.snello` | `Handler`, `Server` and the serving functions |
| `mux.snello` | `ServeMux`, `HandlerFunc` |
| `pubsub.snello` | `PubSub`, its registry of channels and patterns, a connection's subscriptions, `AllowedSubscribed` |
| `output.snello` | a subscriber's output buffer: what is not yet written to it under one lock, and the write half of its socket under another |
| `pattern.snello` | `MatchPattern`, Redis's glob |

## The library: the protocol

### Commands are lent, not copied

A handler is given a `Command` that borrows the connection's buffer for the call: `cmd.Arg(1)` is a `ref []byte` into the bytes read, and a handler that tried to keep one past its call is refused by the compiler. A command is a view: the bytes and their layout it borrows, and its place in its batch. Its arguments are offsets the parser writes once per batch into vectors the connection reuses, so serving a command allocates nothing. Whoever reads owns the bytes and the layout, a connection, a `Reader`, what `Parse` returns, and lends views of them.

A slice cannot hold borrows, so there is no slice of arguments: `cmd.Arg(i)` returns `(ref []byte)?`, `None` past the last, `cmd.Len()` is their number, `cmd.Args()` walks them, and `cmd.Is("set")` compares the name without case.

### What the parser reads

Every complete command of a read is parsed, in order, and run; a partial one waits for more bytes.

- **RESP**: `*N\r\n` then `N` bulk strings, `$len\r\n`, the bytes, `\r\n`. `*0` and a negative `N` are skipped, as Redis skips them, and a count that is not a number is `invalid multibulk length`; a count or a length is read as Redis reads one, an optional minus sign then digits with no leading zero, so `+1`, `01` and `-0` are refused; a bulk's length is at least 0; a bulk's bytes may hold anything. An element that is not a bulk string is `expected '$', got 'c'`.
- **Inline**: a line ending at `\n`, a `\r` before it dropped, split at spaces; an empty line is skipped. A token may be quoted with `"` or `'`, which then keeps its spaces; inside quotes `\n`, `\r` and `\t` are the control characters and a backslash before any other character is that character. A quote must start a token and its end must end one. An inline command's raw form is written again as a RESP array.
- **Tile38**: `$len payload\r\n`, read by `ReadNextCommand` alone.
- **Errors**: `unbalanced quotes in request`, `invalid bulk length`, `invalid multibulk length`, `expected '$', got 'c'` and `invalid message`, each written to the client as `ERR Protocol error: ...` after the commands of the read before it are run; then the connection is closed and its handler told.
- **Limits**: a bulk string is at most 512 MB, Redis's default `proto-max-bulk-len`, and an array at most 1,048,576 elements, so a client cannot make the server reserve memory it never sends. A line is waited for up to 64 KB, Redis's bound: one longer is `too big inline request`, `too big mbulk count string` or `too big bulk count string`. The buffer grows only as bytes arrive, never by a length a header claims.

`Parse(raw)` reads exactly one command, `Incomplete` and `TooMuchData` otherwise. `ReadNextCommand(packet)` reads one of any form and says which, `Redis`, `Tile38` or `Telnet`, and where the rest of the packet starts. A `Reader` reads the commands of a stream a batch at a time.

### Values

`ReadNextValue(packet)` reads any RESP value in place, for a client or a proxy: `None` for one whose bytes have not all come, a `Failure` for bytes that are no value. A `Value` lends its `Raw`, `Bytes` and `Text`; `Type` is `SimpleStringType`, `ErrorType`, `IntegerType`, `BulkStringType` or `ArrayType`; `IsNull`, `Len`, `Int() i64?` and `Float() f64?` read it, `Elements()` walks an array, and `Get(key)` finds a value by its key in an array of pairs. Nested arrays are read with one count of the elements left, never recursion, so no depth can overflow a task's stack. There is no map of values: a map cannot hold values that borrow.

### Replies

The `Append` functions write each reply at the end of a byte slice: `AppendString`, `AppendError`, `AppendInt`, `AppendUint`, `AppendBulk`, `AppendBulkString`, `AppendArray`, `AppendNull`, `AppendOK`, `AppendTile38`, `AppendBulkFloat`, `AppendBulkInt`, `AppendBulkUint`, `AppendNullArray`. A simple string or an error has its line breaks written as spaces; a number written as a bulk string is written in place, its digits counted first, with nothing allocated.

A floating-point number is written as Redis 7.2 writes a double: `nan`, `inf`, `-inf`, `0` and `-0` by name, a whole number up to 2^62 as an integer, `1700000000`, and any other in the fewest digits that read back as it, laid out as Redis's fpconv lays them out, with an exponent only for a whole number with seven zeros or more after its digits, `1e+21`, or a fraction that starts seven places or more after the point, `1e-7`.

`AppendAny<T>` writes any value as the reply its type calls for, chosen by compile-time reflection, so nothing is looked up when it runs and a type it cannot write is refused when the program is compiled:

| A value of | is written as |
|---|---|
| `SimpleString`, `SimpleInt`, `SimpleError` | a simple string, an integer, an error |
| a type that implements `Marshaler` | what its `MarshalRESP` writes |
| a type that implements `Error` | an error, `ERR ` put before a message whose first word is not in capitals |
| `T?` | `None` as the null bulk string, `Some(v)` as `v` |
| `string`, `[]byte` | a bulk string |
| `bool` | a bulk `1` or `0` |
| an integer of any size | a bulk string of its digits |
| `f32`, `f64` | a bulk string, as Redis writes a double, an `f32` in the fewest digits that read back as the `f32` |
| `[]E`, `[N]E` | an array, each element as `E` is |
| `map[K]V` | an array of keys and values, the keys strings or integers in order, so that a reply does not change from run to run |
| a struct | an array of its fields' names and values |

Reflection has no arm for `Result<T, E>`, so a handler writes `Ok` and `Err` as it chooses.

### The package's error is a `Failure`

Every error the package returns is a `Failure`: its `Kind` is `Protocol`, `Incomplete`, `TooMuchData`, `Ended`, `Stream`, `Detached`, `NotServing` or `Registration`, and a `Stream` failure keeps the `io.Error` its `Cause` gives. It implements the predeclared `Error` trait and is named apart from it, since a package that declares a type named `Error` hides the trait from a reflection arm, `match T { Error => ... }`, which `AppendAny` needs.

## The library: the server framework

### A handler

A `Handler<C>` serves the commands of every connection: `ServeRESP(conn mut Conn<C>, cmd ref Command)` is called for each, in the order a connection sent them. Its other methods have defaults:

- `Accept(conn)` is called as a connection is accepted, and `false` closes it with no `Closed`;
- `Closed(conn, reason Failure?)` is called as a connection ends: `None` when the client ended it or the handler closed it, else what ended it;
- `Detached(conn DetachedConn<C>)` is given a connection the handler detached, and closes it unless the handler takes it;
- `AcceptError(e)` is told an accept that failed; the server goes on, waiting from 5 ms up to a second between failures, so that a process out of descriptors does not spin.

One handler serves every connection: the server holds it in a `sync.Arc` and lends it to each call, so a handler is never cloned and what it changes is held in `sync`'s types. The trait refines `Send`, so that a `ServeMux` holds handlers of many types as trait values. A handler is a value of a type and not a function, since a Snello closure that captures state cannot yet be kept.

### A connection

`Conn<C>` is a connection as its handler sees it:

- the writers, from `ReplyWriter`: `WriteString`, `WriteError`, `WriteInt`, `WriteInt64`, `WriteUint64`, `WriteBulk`, `WriteBulkString`, `WriteBulkFloat`, `WriteArray`, `WriteNull`, `WriteNullArray`, `WriteUnknownCommand`, `WriteRaw`, `WriteAny`; and `WriteBulkFrom(n, r)`, which flushes the replies before it and copies exactly `n` bytes from a reader to the client, so that a large value is never held whole;
- `Context() (ref C)?` and `SetContext(v C)`: the handler's state for the connection, typed;
- `Close()`: the replies are flushed and the connection ended once the handler returns; the rest of the batch is not run;
- `Detach()`: the connection becomes the handler's, given to its `Detached` with the commands not yet run;
- `cmd.Pipeline()` and `conn.SkipPipeline()`: a handler takes the commands after this one and tells the server not to run them;
- `Subscribed()`, whether it is in Redis's subscribed context, and `WriteSubscribedOnly(name)`, Redis's refusal of a command there;
- `SetReadBuffer(n)`, `RemoteAddr()`, and `NetConn()`, the socket, or `None` once a subscription split it.

`ReplyWriter` is a trait with the reply buffer as its field and every `Write` method as a default, so `Writer`, `Conn` and `DetachedConn` share the methods, written once.

A `DetachedConn` has the writers, `ReadCommand`, `Flush` and `Close`. Its `ReadCommand` gives the commands left from the batch first, then reads the socket; a protocol error is returned, not written. The command it returns is lent from the connection, so a handler copies what its reply needs before it writes the reply.

### Serving

| Call | What it does |
|---|---|
| `ListenAndServe(address, handler)` | TCP at `host:port`, `:6379` for every address, until the server ends |
| `ListenAndServeNetwork(network, address, handler)` | `tcp`, `tcp4`, `tcp6`, or `unix` at a socket's path |
| `Serve(listener, handler)`, `ServeUnix(listener, handler)` | on a listener the program made |
| `NewServer(address, handler)`, `NewServerNetwork(...)` | a `Server`, a handle: a clone is the same server |
| `Server.ListenAndServe()`, `ListenServeAndSignal(signal)`, `Serve(l)`, `ServeUnix(l)` | serve; `ListenServeAndSignal` sends the listen's outcome first |
| `Server.Close()` | stop accepting, end every connection, `NotServing` when not serving |
| `Server.Addr()` | the address listened on, `None` before |
| `Server.SetIdleClose(d)` | close a connection that sends nothing for `d` |

Each connection is a task of its own, so reading, parsing, running the handler and writing happen on every core at once: what Valkey's I/O threads give a single-threaded keyspace, Larder has without a second kind of thread. A batch's replies go out in one write. The server's connections are tasks of its group: `Close` cancels the group, every connection's read ends, its `Closed` runs, and `ListenAndServe` returns once all have ended. A read's deadline is set before each read when an idle time is set.

### Routing

`ServeMux<C>` is a handler that serves each command by the handler registered for its name, compared without case: `Handle(name, handler)` and `HandleFunc(name, func)`, which return a `Failure` of Kind `Registration` for an empty name, one over 64 bytes, and a second registration of a name, and never panic. A command is looked up by its name's lower case written into a 64-byte buffer on the stack, so dispatch allocates nothing. An unknown command is answered as Redis 7 answers it, by `WriteUnknownCommand`: `ERR unknown command 'FOO', with args beginning with: 'a' 'b' `, the name as it was sent cut at 128 bytes and the arguments written while they are under 128 bytes, the last cut to fit, so that a client's long name is never sent back whole. `cmd.ArgIs(i, "nx")` compares an argument without case, as `cmd.Is` compares the name.

### Publish and subscribe

It needs Snello's `net` to split a connection into its two directions, which `Conn.Split` does from Snello 0.1.0-beta.2.

Pub/sub is the library's, `PubSub`, so that any server made with Larder has it, and `cmd/larder` serves Redis's commands with it. It follows Redis 7.2, `pubsub.c`, for what a client sees, the replies word for word, and differs only where Larder runs on every core where Redis runs on one thread.

**What a client sees**, as Redis 7.2 gives it over RESP2:

- `SUBSCRIBE channel...` and `PSUBSCRIBE pattern...` answer each channel or pattern with `subscribe`, the channel and the count, or `psubscribe`, the pattern and the count, the count being the connection's channels and patterns together. A channel subscribed to twice is answered twice and held once.
- `UNSUBSCRIBE [channel...]` and `PUNSUBSCRIBE [pattern...]` answer each with `unsubscribe` or `punsubscribe` and the count left; with no argument they take out every channel, or every pattern, of the connection, each answered, and one answer with a null name and the count when there was none.
- `SSUBSCRIBE`, `SUNSUBSCRIBE` and `SPUBLISH` are the same on channels of a namespace of their own, as Redis's shard channels are on a server that is not a cluster: `ssubscribe`, `sunsubscribe` and `smessage`, their count only the shard channels, and no pattern reaches them.
- `PUBLISH channel message` sends `message`, the channel and the message to every connection subscribed to the channel, in the order they subscribed, then `pmessage`, the pattern, the channel and the message, to every connection subscribed to a pattern the channel matches, the patterns in the order they were first subscribed to, and replies how many it sent to, a connection subscribed to two matching patterns counted twice, as Redis counts it.
- A connection with a subscription is in Redis's subscribed context, which it leaves when its count of channels, patterns and shard channels is back to none: a command but `SUBSCRIBE`, `SSUBSCRIBE`, `PSUBSCRIBE`, `UNSUBSCRIBE`, `SUNSUBSCRIBE`, `PUNSUBSCRIBE`, `PING`, `QUIT` and `RESET` is refused, after the checks that it exists and of its arguments' number, with `ERR Can't execute 'get': only (P|S)SUBSCRIBE / (P|S)UNSUBSCRIBE / PING / QUIT / RESET are allowed in this context`, and `PING` answers an array, `pong` and its argument, or an empty one.
- `RESET` takes out every subscription of the connection and its name, and answers `RESET`; Larder has no other state of a connection for it to reset.
- `PUBSUB CHANNELS [pattern]`, `PUBSUB NUMSUB [channel...]`, `PUBSUB NUMPAT`, `PUBSUB SHARDCHANNELS [pattern]`, `PUBSUB SHARDNUMSUB [channel...]` and `PUBSUB HELP`, a channel listed while it has a subscriber; `INFO`'s `# Stats` gains `pubsub_channels`, `pubsub_patterns` and `pubsubshard_channels`.

**Patterns** are matched as Redis's `stringmatchlen` matches them, with case: `*`, `?`, `[...]` with ranges and `^`, and `\`, its answer for every pattern, a class left open and a range written backwards among them. Redis's matcher recurses at each `*` and stops a search once the rest of the pattern has failed from every place after a star; that is the classic matcher that keeps one place to go back to, the last star's, which gives the same answers in a loop and in time the product of the two lengths at most, as Russ Cox's "Glob Matching Can Be Simple And Fast Too" shows, so Larder's matcher is that loop and never recurses. Redis refuses a match deeper than a thousand stars, its guard against abusive patterns, and Larder's loop counts the stars it passes and refuses the same matches.

**Who writes to a subscriber's socket.** A subscriber's connection is written by its own replies and by every connection that publishes to it, while its task waits for its next command, and a task cannot wait on a socket and on anything else at once. So the connection's first subscription splits its socket: its task keeps the read half, and the write half goes into an **output buffer**. Whoever sends to the connection writes its socket itself, in its own task, and no other task is started for it. An output buffer has two locks, a `sync.Mutex` each:

- the **queue's** guards the bytes pushed and not yet written, and is held only to put bytes in or take them out, so a push never waits on a socket, and neither does a look at whether the output buffer is open, which `PUBSUB` and `INFO` take;
- the **socket's** guards the write half, and is held for the length of a write by the task that flushes, which takes what the queue holds, leaving an empty buffer in its place, and writes it, so a reply and a message never cross.

A task takes the socket's lock before the queue's, never the other way, and takes the socket's with no lock of the registry held.

- A publisher pushes a copy of the message into each subscriber's output buffer. The push that finds an output buffer empty is the one to **flush** it, and so is each push that takes it past another 64 KiB, so that a subscriber whose first flusher waits on another socket is written by the next.
- A `PUBLISH` from a connection keeps the output buffers it is to flush on that connection, which writes each, once its batch of commands is run, in one write, as Valkey writes what an event loop's pass put in a client's buffer. The output buffers a handler fills outside a batch, in `Accept` or `Closed`, are flushed as it returns, and those of a batch before the connection's own flush or a `WriteBulkFrom`, which may wait on its own client. `PublishNow`, for a program's own task, flushes before it returns.
- The connection's own replies go through the output buffer at the end of each batch, written after what it holds, and before each subscription's answer, so a message published while it runs a batch may come between two of its replies, where Redis runs a pipeline's commands with no other client's between them.

Two `PUBLISH`es run at once on two cores may reach a connection subscribed to a channel and to a pattern that matches it as two `message`s and then two `pmessage`s, where Redis, on one thread, sends each message's pair together.

**A subscriber that does not read.** A flush waits on the subscriber's socket, so the task that flushes a subscriber whose socket is full waits on it, and so does any other task that comes to flush it meanwhile; a task that only pushes does not. The wait is bounded for each subscriber: a write not done within ten seconds, or the time `SetWriteWait` gives the `PubSub`, drops the output buffer, as does a write that fails. The time is the whole write's, not the time since its last byte, so that a client reading a byte now and then cannot hold a publisher: a subscriber is to take what it is owed within it. A publisher flushes its subscribers one after another, so it waits that long on each one that reads nothing, once, since the subscriber is then dropped. An output buffer that reaches 32 MiB of what is published to it, unwritten, the hard limit Redis gives a pub/sub client's output, is dropped too, which bounds what a subscriber holds while a task waits to flush it; the connection's own replies are not counted. So a subscriber is dropped once it has not taken a write in that time, where Redis holds 32 MiB for it first, or 8 MiB for a minute, and never has a publisher wait. A dropped output buffer lets what it holds go, ends the connection's sending, so the client reads an end, and takes nothing more; a `PUBLISH` no longer counts its subscriber, and takes it out of the registry; `PUBSUB NUMSUB`, `NUMPAT`, `CHANNELS` and `INFO` do not count it. Its task still waits on its read half, which nothing in Snello lets another task end: a half of a split connection cannot close the socket under the other by design. So the connection ends at the next command it reads, whose reply the dropped output buffer refuses, at the client's end, or within 60 seconds: while subscribed, the read waits 60 seconds at a time and, at each, ends if the output buffer was dropped, a detached connection's read too. A subscriber has no idle time, as Redis gives a pub/sub client none: the server's `--idle` does not apply while it is subscribed. A write cut short by a cancel of its task's scope drops its subscriber as a failed write does: a `PublishNow` under a `task.Within` whose deadline passes, and a server closed while one of its connections flushes.

**A connection's end.** It first flushes the output buffers its batch filled, then takes its subscriptions out of the registry, so no publisher pushes anything more to it. Closed by its handler, `QUIT` among them, by the client, or by a protocol error, whose answer is to reach the client, it writes what the output buffer holds, and ends the sending, so a client that half-closes its socket still reads its last replies; ended by a failure, it lets what the output buffer holds go. A connection stays split once it leaves the subscribed context, its replies still written through the output buffer, each batch's given the same ten seconds, where a connection that never subscribed waits on its client as long as it takes.

**The registry.** The channels are spread over 64 shards by their hash, `hash/maphash` under the `PubSub`'s own seed, as the store spreads keys, each shard a `sync.RwLock` of a map from channel to its subscribers in the order they came, so that publishers to different channels rarely meet and publishers to one channel share its shard's read lock. The patterns are one list under one `sync.RwLock`, which a `PUBLISH` reads, as Redis walks every pattern on every publish, and skips when a count of the patterns says there is none. The shard channels have a registry of the same kind. A subscriber in a list is its connection's number and a clone of its output buffer's `Arc`.

- **Locks in one order.** A publisher holds a shard's read lock while it puts the message in each output buffer; a subscription holds the shard's write lock while it adds the subscriber and puts its answer in the output buffer. Both take the registry's lock before the output buffer's queue lock, never the other way, and neither holds it across a write to a socket, so they cannot wait on each other, nor on a subscriber that reads nothing, and a subscription's answer is in the output buffer before any message the channel brings it, and an unsubscription's answer after the last one.
- **A connection's own subscriptions**, the channels, patterns and shard channels it holds, are kept by the connection, which alone changes them, for its counts, for an `UNSUBSCRIBE` of all, and for taking them all out of the registry when it ends.
- A channel with no subscriber left is taken out of its map, as Redis takes it out; the map's table keeps its size, as Snello's maps do not shrink, so a shard that once held millions of channels keeps the table of its largest size.

**The library's API.** `NewPubSub()` returns a `PubSub`, a handle, a clone the same registry, `Send`. Its `Subscribe`, `Psubscribe`, `Ssubscribe`, `Unsubscribe`, `Punsubscribe`, `Sunsubscribe` and `Reset` take the connection and the command and write Redis's answers; `Publish(conn, channel, message)` and `Spublish` take the publishing connection, whose batch's end writes the subscribers' output buffers, and `PublishNow` and `SpublishNow` publish from a program's own task and write them before they return, so a cancel of that task's scope, a `task.Within`'s deadline among them, cuts a write short and drops its subscriber; each returns the count of subscribers sent to. `SetWriteWait(wait)` sets how long a write to a subscriber's socket may take before it is dropped, ten seconds otherwise. `Channels(pattern)`, `NumSub(channel)`, `NumPat()`, `NumChannels()` and the shard ones answer `PUBSUB` and `INFO`. A connection subscribes through one `PubSub`, whose registry its subscriptions are in until it ends. A `Conn` gains `Subscribed()`, whether it is in the subscribed context, and `WriteSubscribedOnly(name)`, Redis's refusal, for a handler's dispatch; `larder.AllowedSubscribed(name)` says whether a command is one the context allows. `larder.MatchPattern(pattern, subject)` is the glob, for a server's own commands too. Once its socket is split, a connection's `NetConn()` returns `None`, since no one value is its socket, and a `DetachedConn` reads from the read half and flushes through the output buffer, so `Detach` means the same on either kind.

**Memory and safety.** A frame pushed into an output buffer is a copy of its own, written by the next flush. An output buffer holds no more of what is published to it than 32 MiB, and of its connection's own replies no more than a batch's. The registry and the output buffers hold no borrow of one another, only `Arc`s that point one way, from the registry to the output buffers, so no cycle keeps one alive, and a connection that ends drops its last ones. Every value two tasks reach is behind a `sync` lock, as the compiler requires of a value shared between tasks.

**How it is measured**, against the latest Valkey, 9.1: `PUBLISH` a second to a channel with no subscriber and with 50 subscribers that read, on four cores, the messages delivered a second and the CPU time; and the memory of 10,000 idle subscribers, each on a channel of its own, a subscriber's bytes. `valkey-benchmark` and `memtier_benchmark` do not subscribe, so the subscribers are Larder's own client, `bench/subscribers`, written in Snello with its `net`; `bench/publishers` publishes the same way, for a run on a machine with no Valkey client.

## The store

`larder/store` is the keyspace: what the server keeps, and what a program embeds when it wants the store without the network. It is shaped by what the spike measured, a Snello server answering `SET` and `GET` from many connections, where throughput was lost to one lock over the keyspace.

### Shards

A `Store` is a handle, a clone the same store, `Send`: its keys are spread over shards, 64 by default and always a power of two, each shard under its own lock, so that connections on different cores rarely meet. A key's shard is chosen by the low bits of its keyed hash, the one the shard's table then uses, so a key is hashed once a command. A command touches one shard at a time.

### The table of a shard

A shard keeps its keys in a table of Larder's own, in the Swiss table's design, its keys and values packed into a block store of the shard's own, so that a key costs its bytes and a few more: what memcached's slabs and Garnet's log do for the same reason. A slot that held a slice, 24 bytes for the block's pointer, length and capacity, and 8 more for the key's length and kind, made the slots 55 bytes of the 103 a key cost at ten million keys, the whole of the distance to Valkey's 96; a slot is now the block's location, 4 bytes, and a key of a 32-byte value costs 58 bytes ([benchmarks.md](benchmarks.md)).

- **One hash a key, keyed.** A key is hashed once by `hash/maphash` under the store's `Seed`, drawn when the store is made, so a client cannot choose keys that all fall in one slot: the low bits choose the shard, the next ones the slot, and the top seven are the slot's tag.
- **The slots.** A shard's table is a power of two of slots, a control byte each, `0xFF` for an empty slot, `0x80` for one whose key was taken out, the tag for a full one, and beside it the slot's location, a `u32`. A lookup reads eight control bytes as one word and compares a key only where its tag matches, one key in 128 by chance, and probes the groups of eight in triangular order, which reaches every group. The table grows to twice its size before it is seven eighths full, slots and taken-out slots counted, and is rebuilt in place of its taken-out slots when they are what fill it.
- **The block.** A key and its value are one block: a byte of flags, whether the block is dead, whether the key holds a sorted set, whether it has a deadline; the key's length and the value's as varints; then the key's bytes and the value's. Its size is exactly that, with no allocator's class to round up to.
- **The block store.** A shard's blocks are packed one after another into chunks of 64 KiB, each filled from its start; a location is a chunk's number and an offset in it. A block larger than a sixteenth of a chunk is a block of its own, kept in the block store's list of large blocks, its location that list's index with the top bit set. A block store's first chunk starts empty and is given twice its room each time it runs out, so that a sorted set of a few members takes a few bytes and not 64 KiB; a block store that fills it is large, and opens each chunk after it whole, since every chunk grown by doubling left the buffers it outgrew behind, a byte a key at ten million keys.
- **Freeing and compaction.** A block taken out, or replaced by a value of another length, is marked dead where it lies, and its chunk counts the bytes still live in it. A chunk below half live is queued, and every write to the shard moves a few of its live blocks to the end of the chunk being filled and points their slots at them, found by their keys, until the queued chunk holds nothing live and is let go: the memory of keys taken out returns without a pause, a few blocks a write. A value written over one of its own length is written in place, so a key written again and again leaves nothing behind.
- **What a slot does not hold.** A deadline is held in the shard's map of the keys that have one, which the sweep walks, so a key with no expiry pays nothing for it, and its block's flags mark only that it has one. A sorted set is held in the shard's map from key to set, its block the key alone: sorted sets are few.

### Reading under the lock

`Get(key, read)` lends the value to a function under the shard's read lock, with nothing copied: the server's function writes it into the reply, and a program's copies what it keeps. The value cannot outlive the call, which the compiler checks, as it does a command's arguments. The function writes and returns, and does not call the store, since a task that waits for a lock it holds panics. Sorted sets are lent the same way, `ReadSorted(key, read)` under the read lock and `ChangeSorted(key, create, change)` under the write lock, so that a `ZADD` of many members is one step for every other task and copies no member it does not keep; `create` says whether a missing key is lent as an empty set, so that a `ZREM` or a `ZADD XX` of a missing key makes no key.

`Expire(key, d, options)` takes Redis's conditions as `ExpireOptions`, `IfNone`, `IfSet`, `IfLater` and `IfSooner`, each that is set holding, so that `XX` with `GT` or `LT` is one call; a key with no expiry is never later and always sooner, as Redis counts it.

### Expiry

An entry may carry an expiry, in milliseconds of the monotonic clock. A key past it is gone for every read at once, and taken out by the next write to it. A shard also keeps the keys that have an expiry in a map of their own, which `Sweep` walks from where it last stopped, twenty keys at a time, taking out those past their expiry, and again at once when more than a quarter were, up to sixteen rounds, so that it never holds a shard's lock long: Redis's active expiry, its incremental walk of the keys with an expiry. The server calls it ten times a second, so that keys nobody reads again do not stay.

### Sorted sets

A sorted set is a B-tree of `(score, id)` in which **each node counts the items under it**, so that a member's rank, and where a range by rank starts, are found in time logarithmic in the set's size, the range then walked one member a step, beside a store of the set's members that finds a member by its bytes, for `ZSCORE` and to find a member's item. Members are ordered by score, and by their bytes for equal scores, as Redis orders them; a score that is no number is refused. Redis and Valkey order a sorted set by a skip list; Dragonfly measured its B+ tree at 2 to 3 bytes of overhead per entry against the skip list's 37, since a node holds many entries. Snello's `btree` keeps order and no counts, so the store has its own.

**A member is kept once.** Each member is a block in a block store of the set's own, the shard's block store's design: the member's bytes, then its score and its id, twelve bytes. Its id is a number the set gives it, the place of its block's location in a slice of `u32`, which stays its id while it is a member and goes to the next member once it is taken out. An index in the Swiss table's design, the one a shard's table is, finds an id by the member's bytes, hashed by `hash/maphash` under the set's own seed, and the tree's items are a score and an id, sixteen bytes, its comparisons reading a member's bytes through its id. A compaction moves a block as a shard's does, and points its id, read from the block's end, at its new place, so neither the index nor the tree changes when a block moves. The tree held the member's bytes in each item and a map from member to score held them again, as Snello's maps hold their own keys, where Redis 7 shares one string between its two: a sorted set of 865K members took 154 MiB against Valkey's 84, and takes 66 MiB kept once.

The tree has a minimum degree of 16: a node holds up to 31 items, a few cache lines, and a set of a million members is four levels deep. Its nodes live in one slice and name their children by place, freed places kept for the next node, so a set is a handful of allocations and no pointers. A node that merges away gives back its items' memory at once, and its place in the slice waits for the next node; a set that shrank keeps the slice of its largest size, a few bytes for each member it once had, as its index keeps its slots, until the set is emptied and its key goes. Giving that back would mean rebuilding the tree under the shard's lock, a pause no command should cause. Insertion splits a full node on the way down, and removal gives each node it enters an item more than the least, from a sibling or by merging with one, so both are one walk down and never back up; a range is a walk with a stack of places. No walk recurses.

### Values and kinds

A key holds a string, an integer kept as a string as Redis keeps it, or a sorted set. A command on a key of another kind is answered `WRONGTYPE Operation against a key holding the wrong kind of value`, as Redis answers.

## The server

`cmd/larder` is the server, built with `make build`, on the library and the store. Its flags, by the standard library's `cli`: `--bind` and `--port`, `-b` and `-p`, 127.0.0.1 and 6379 by default, `--unix` for a Unix socket's path in their place, `--shards`, 64 by default, `--idle`, `--log-level` and `--log-format`, and `--version`. An interrupt or a request to end closes the server, which ends every connection before the program ends; a task calls the store's `Sweep` ten times a second.

The server is one handler with a table of its commands, each a function and the number of arguments it takes, as Redis's table has them, and for a command with subcommands, `CLIENT`, `CONFIG`, `COMMAND` and `PUBSUB`, each subcommand with its own: the handler looks a command up by its name's lower case, written into a buffer on the stack, checks its arguments' count, then its subcommand, that it exists and its arguments' count, then, for a connection in the subscribed context, that the context allows it, named in full, `config|get`, as Redis checks in that order, and calls it, so that no command checks its own arity and dispatch allocates nothing but a container's full name. The store and the `PubSub` are shared through the handler, never cloned for a connection.

The commands of the first release:

| Group | Commands |
|---|---|
| connection | `PING`, `ECHO`, `QUIT`, `SELECT 0`, `CLIENT SETNAME`, `GETNAME` and `SETINFO`, `RESET` |
| strings | `SET` with `NX`, `XX`, `GET`, `EX`, `PX` and `KEEPTTL`; `GET`, `SETNX`, `GETDEL`, `MGET`, `MSET`, `APPEND`, `STRLEN`, `INCR`, `DECR`, `INCRBY`, `DECRBY` |
| keys | `DEL`, `EXISTS`, `EXPIRE` and `PEXPIRE` with `NX`, `XX`, `GT` and `LT`, `TTL`, `PTTL`, `PERSIST`, `TYPE`, `DBSIZE`, `FLUSHALL`, `FLUSHDB` |
| sorted sets | `ZADD` with `NX`, `XX`, `GT`, `LT`, `CH` and `INCR`; `ZINCRBY`, `ZREM`, `ZSCORE`, `ZRANK` with `WITHSCORE`, `ZCARD`, `ZRANGE` by rank with `WITHSCORES` |
| server | `INFO`, `CONFIG GET`, `COMMAND COUNT` and `DOCS` |
| pub/sub | `SUBSCRIBE`, `PSUBSCRIBE`, `SSUBSCRIBE`, `UNSUBSCRIBE`, `PUNSUBSCRIBE`, `SUNSUBSCRIBE`, `PUBLISH`, `SPUBLISH`, `PUBSUB CHANNELS`, `NUMSUB`, `NUMPAT`, `SHARDCHANNELS`, `SHARDNUMSUB` and `HELP` |

A command's replies and errors are Redis's, word for word, so that a client reads them as it reads Redis's: `ERR wrong number of arguments for 'get' command`, `ERR value is not an integer or out of range`, `WRONGTYPE ...`, a subcommand's arity named `client|setname` and an unknown subcommand cut at 128 bytes, as Redis names and cuts them; a score is written as Redis writes a double, and read as `strtod` reads one, hexadecimal taken and a number too small for a double refused. Options are read as Redis reads them: `SET`'s every option before its expiry's value, an option given twice taking its last value, an expiry past what a 64-bit count of milliseconds since 1970 holds refused, and under `ZADD INCR` the score `GT` and `LT` compare is the incremented one. `MGET`, `MSET`, `DEL` and `EXISTS` of several keys take each key under its own shard's lock, so they are atomic per key, not across keys, and [commands.md](commands.md) says so. `ZRANGE` takes no `BYSCORE`, `BYLEX`, `REV` or `LIMIT`, and `CONFIG GET` no pattern but a name or `*`, in the first release; an expiry longer than about 292 years, the longest a Snello duration is, is held to it. A subscriber that does not read is dropped once a write to it is not done within ten seconds, where Redis holds up to 32 MiB for it, and its connection is closed at its next command, the client's end or within 60 seconds, not at once, as the pub/sub section says; a message published between two of a subscriber's commands may come between their answers, where Redis runs a pipeline's commands with no other client's between them. Saving the keyspace to disk is not in the first release, and the README says so.

## Memory and safety

Every rule holds as everywhere in Snello: no collector, one owner for each value, borrows that end before what they borrow. A connection's buffer is owned by its task; a command borrows it for the handler's call. What connections share, the store's shards, is in `sync.Arc` with a lock each, and the compiler refuses a race. No function panics on what a client sends or a program passes, and recursion is kept off every path a connection's task runs, nested values and tree walks included, so a task's stack stays small.

## How it is measured

`redis-benchmark -t set,get -n 10000000 -r 1000000 -P 512 -c 512` against Valkey and Larder, on one core and on every core, then `memtier_benchmark` for the latency's tail and the peak memory as the store grows, and `ZADD` and `ZRANGE` for the sorted sets. The machine, the versions and the commands go with every table, and a row Larder loses is published as it is. The results are in [benchmarks.md](benchmarks.md).

## The name

A larder is the cool store room beside a kitchen where food is kept ready to hand: provisions are put in, taken out at once when the cook needs them, and put back. The word comes through Old French *lardier*, a store for bacon, from *lard*. Larder keeps data the same way: in memory, ready to be taken out at once, as a data store that speaks Redis's protocol is for.
