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
| `any.snello` | `AppendAny`, its marker types and `Marshaler` |
| `writer.snello` | `ReplyWriter`, every `Write` method once, and `Writer` |
| `reader.snello` | `Reader`, and the read buffer a connection shares with it |
| `conn.snello` | `Conn`, `DetachedConn` |
| `server.snello` | `Handler`, `Server` and the serving functions |
| `mux.snello` | `ServeMux`, `HandlerFunc` |

## The library: the protocol

### Commands are lent, not copied

A handler is given a `Command` that borrows the connection's buffer for the call: `cmd.Arg(1)` is a `ref []byte` into the bytes read, and a handler that tried to keep one past its call is refused by the compiler. A command is a view: the bytes and their layout it borrows, and its place in its batch. Its arguments are offsets the parser writes once per batch into vectors the connection reuses, so serving a command allocates nothing. Whoever reads owns the bytes and the layout, a connection, a `Reader`, what `Parse` returns, and lends views of them.

A slice cannot hold borrows, so there is no slice of arguments: `cmd.Arg(i)` returns `(ref []byte)?`, `None` past the last, `cmd.Len()` is their number, `cmd.Args()` walks them, and `cmd.Is("set")` compares the name without case.

### What the parser reads

Every complete command of a read is parsed, in order, and run; a partial one waits for more bytes.

- **RESP**: `*N\r\n` then `N` bulk strings, `$len\r\n`, the bytes, `\r\n`. `N` is at least 1; a bulk's length is at least 0; a bulk's bytes may hold anything. An element that is not a bulk string is `expected '$', got 'c'`.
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
- `SetReadBuffer(n)`, `RemoteAddr()`, `NetConn()`.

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

**Paused until Snello's `net` can split a connection, snello-lang/snello#249.** A subscriber's connection waits for its own commands while other connections publish to it, so one task reads the socket while others write to it; a `net.Conn` today is read and written by its one owner, and a task cannot wait on a socket and a channel at once. With `Conn.Split()`, a subscriber's task reads from the read half and the publishers share the write half under a lock. The design then is Redis's: `subscribe`, `psubscribe`, `unsubscribe` and `punsubscribe` arrays with the connection's count of channels and patterns together, `message` and `pmessage` arrays, a subscribed connection taking `SUBSCRIBE`, `PSUBSCRIBE`, `UNSUBSCRIBE`, `PUNSUBSCRIBE`, `PING` and `QUIT` alone, exact subscribers sent a message before patterns, and patterns matched as Redis's globs, `*`, `?`, `[...]` and `\`, with a bound on the work of one match.

## The store

`larder/store` is the keyspace: what the server keeps, and what a program embeds when it wants the store without the network. It is shaped by what the spike measured, a Snello server answering `SET` and `GET` from many connections, where throughput was lost to one lock over the keyspace.

### Shards

A `Store` is a handle, a clone the same store, `Send`: its keys are spread over shards, 64 by default and always a power of two, each shard under its own lock, so that connections on different cores rarely meet. A key's shard is chosen by `hash/fnv` of its bytes; that hash is unseeded, and choosing it is harmless, since a client who sends keys to one shard only makes them wait on one lock, as all keys did with one lock, while the table inside the shard stays seeded. A command touches one shard at a time.

### The table of a shard

A shard keeps its keys in Snello's own `map[string]entry`: a Swiss table, hashed by wyhash with a seed drawn from the system's random source when the program starts, so a client cannot choose keys that all fall in one slot and slow the table down. Larder has no hash and no table of its own.

An entry holds the key's value and its expiry. A key costs two blocks, its string in the map and its value in the entry. Valkey 8.1 saves about 20 bytes a key and up to 10% of throughput by keeping a key and its value in one block of a table of its own; that needs a seeded hash of bytes the program can call, which Snello's standard library does not give, so Larder keeps the standard table, is measured against Valkey, and takes the one-block table up only if the measure shows the two blocks lose.

A `SET` of a key that is there writes the new value over the old one's buffer when that buffer is not much larger, so that a key written again and again allocates nothing; a buffer much larger is let go, so a key that once held a large value does not keep its memory.

### Reading under the lock

`Get(key, read)` lends the value to a function under the shard's read lock, with nothing copied: the server's function writes it into the reply, and a program's copies what it keeps. The value cannot outlive the call, which the compiler checks, as it does a command's arguments. The function writes and returns, and does not call the store, since a task that waits for a lock it holds panics. Sorted sets are lent the same way, `ReadSorted(key, read)` under the read lock and `ChangeSorted(key, create, change)` under the write lock, so that a `ZADD` of many members is one step for every other task and copies no member it does not keep; `create` says whether a missing key is lent as an empty set, so that a `ZREM` or a `ZADD XX` of a missing key makes no key.

`Expire(key, d, options)` takes Redis's conditions as `ExpireOptions`, `IfNone`, `IfSet`, `IfLater` and `IfSooner`, each that is set holding, so that `XX` with `GT` or `LT` is one call; a key with no expiry is never later and always sooner, as Redis counts it.

### Expiry

An entry may carry an expiry, in milliseconds of the monotonic clock. A key past it is gone for every read at once, and taken out by the next write to it. A shard also keeps the keys that have an expiry in a map of their own, which `Sweep` walks from where it last stopped, twenty keys at a time, taking out those past their expiry, and again at once when more than a quarter were, up to sixteen rounds, so that it never holds a shard's lock long: Redis's active expiry, its incremental walk of the keys with an expiry. The server calls it ten times a second, so that keys nobody reads again do not stay.

### Sorted sets

A sorted set is a B-tree of `(score, member)` in which **each node counts the items under it**, so that a member's rank and a range by rank are found in time logarithmic in the set's size, beside a map from member to score for `ZSCORE` and to find a member's item. Members are ordered by score, and by their bytes for equal scores, as Redis orders them; a score that is no number is refused. Redis and Valkey order a sorted set by a skip list; Dragonfly measured its B+ tree at 2 to 3 bytes of overhead per entry against the skip list's 37, since a node holds many entries. Snello's `btree` keeps order and no counts, so the store has its own.

The tree has a minimum degree of 16: a node holds up to 31 items, a few cache lines, and a set of a million members is four levels deep. Its nodes live in one slice and name their children by place, freed places kept for the next node, so a set is a handful of allocations and no pointers. A node that merges away gives back its items' memory at once, and its place in the slice waits for the next node; a set that shrank keeps the slice of its largest size, a few bytes for each member it once had, as its map from member to score keeps its table, until the set is emptied and its key goes. Giving that back would mean rebuilding the tree under the shard's lock, a pause no command should cause. Insertion splits a full node on the way down, and removal gives each node it enters an item more than the least, from a sibling or by merging with one, so both are one walk down and never back up; a range is a walk with a stack of places. No walk recurses.

A member is kept twice, as the map's key and in the tree's item, where Redis 7 shares one string between its two; sharing it would need the map to hold a borrow of the tree, which Snello's maps do not. The measure against Valkey decides whether that costs enough to change.

### Values and kinds

A key holds a string, an integer kept as a string as Redis keeps it, or a sorted set. A command on a key of another kind is answered `WRONGTYPE Operation against a key holding the wrong kind of value`, as Redis answers.

## The server

`cmd/larder` is the server, built with `make build`, on the library and the store. Its flags, by the standard library's `cli`: `--bind` and `--port`, `-b` and `-p`, 127.0.0.1 and 6379 by default, `--unix` for a Unix socket's path in their place, `--shards`, 64 by default, and `--idle`. An interrupt or a request to end closes the server, which ends every connection before the program ends; a task calls the store's `Sweep` ten times a second.

The server is one handler with a table of its commands, each a function and the number of arguments it takes, as Redis's table has them: the handler looks a command up by its name's lower case, written into a buffer on the stack, checks its arguments' count, and calls it, so that no command checks its own arity and dispatch allocates nothing. The store is shared through the handler, never cloned for a connection.

The commands of the first release:

| Group | Commands |
|---|---|
| connection | `PING`, `ECHO`, `QUIT`, `SELECT 0`, `CLIENT SETNAME`, `GETNAME` and `SETINFO` |
| strings | `SET` with `NX`, `XX`, `GET`, `EX`, `PX` and `KEEPTTL`; `GET`, `SETNX`, `GETDEL`, `MGET`, `MSET`, `APPEND`, `STRLEN`, `INCR`, `DECR`, `INCRBY`, `DECRBY` |
| keys | `DEL`, `EXISTS`, `EXPIRE` and `PEXPIRE` with `NX`, `XX`, `GT` and `LT`, `TTL`, `PTTL`, `PERSIST`, `TYPE`, `DBSIZE`, `FLUSHALL`, `FLUSHDB` |
| sorted sets | `ZADD` with `NX`, `XX`, `GT`, `LT`, `CH` and `INCR`; `ZINCRBY`, `ZREM`, `ZSCORE`, `ZRANK` with `WITHSCORE`, `ZCARD`, `ZRANGE` by rank with `WITHSCORES` |
| server | `INFO`, `CONFIG GET`, `COMMAND COUNT` and `DOCS` |

A command's replies and errors are Redis's, word for word, so that a client reads them as it reads Redis's: `ERR wrong number of arguments for 'get' command`, `ERR value is not an integer or out of range`, `WRONGTYPE ...`, a subcommand's arity named `client|setname` and an unknown subcommand cut at 128 bytes, as Redis names and cuts them; a score is written as Redis writes a double, and read as `strtod` reads one, hexadecimal taken and a number too small for a double refused. Options are read as Redis reads them: `SET`'s every option before its expiry's value, an option given twice taking its last value, an expiry past what a 64-bit count of milliseconds since 1970 holds refused, and under `ZADD INCR` the score `GT` and `LT` compare is the incremented one. `MGET`, `MSET`, `DEL` and `EXISTS` of several keys take each key under its own shard's lock, so they are atomic per key, not across keys, and the README says so. `ZRANGE` takes no `BYSCORE`, `BYLEX`, `REV` or `LIMIT`, and `CONFIG GET` no pattern but a name or `*`, in the first release; an expiry longer than about 292 years, the longest a Snello duration is, is held to it. Pub/sub comes with snello-lang/snello#249; saving the keyspace to disk is not in the first release, and the README says so.

## Memory and safety

Every rule holds as everywhere in Snello: no collector, one owner for each value, borrows that end before what they borrow. A connection's buffer is owned by its task; a command borrows it for the handler's call. What connections share, the store's shards, is in `sync.Arc` with a lock each, and the compiler refuses a race. No function panics on what a client sends or a program passes, and recursion is kept off every path a connection's task runs, nested values and tree walks included, so a task's stack stays small.

## How it is measured

`redis-benchmark -t set,get -n 10000000 -r 1000000 -P 512 -c 512` against Valkey and Larder, on one core and on every core, then `memtier_benchmark` for the latency's tail and the peak memory as the store grows, and `ZADD` and `ZRANGE` for the sorted sets. The machine, the versions and the commands go with every table, and a row Larder loses is published as it is.
