# Larder

<p>
  <a href="https://github.com/Tochemey/larder/actions/workflows/test.yml"><img alt="Tests" src="https://img.shields.io/github/actions/workflow/status/Tochemey/larder/test.yml?label=tests"></a>
  <a href="https://github.com/snello-lang/snello"><img alt="Written in Snello" src="https://img.shields.io/badge/written%20in-Snello-2563EB"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/Tochemey/larder?label=license"></a>
</p>

Larder is an in-memory data store that speaks Redis's protocol, written in [Snello](https://github.com/snello-lang/snello). Any Redis client talks to it. It is also the library it is built from, for a Snello program that wants to speak the protocol or keep a keyspace of its own.

- **Every core.** Each connection is a task of its own, so commands are read, run and answered on every core at once, and the keys are spread over shards, each under its own lock.
- **No collector.** Snello frees memory where its owner ends, so no pause grows with the size of the store.
- **No copies.** A command's arguments are lent from the bytes read, and a value is written into its reply under the shard's lock; the compiler refuses a handler that would keep either past its call.
- **Sorted sets on a B-tree** that counts its items, Larder's own, so a member's rank, and where a range by rank starts, are found in time logarithmic in the set's size, the range then read in order.

## The name

A larder is the cool store room beside a kitchen where food is kept ready to hand: provisions are put in, taken out at once when the cook needs them, and put back. The word comes through Old French *lardier*, a store for bacon, from *lard*. Larder keeps data the same way: in memory, ready to be taken out at once, as a data store that speaks Redis's protocol is for.

## Running the server

Larder is built with Snello, 0.1.0-rc.0 or later. [Install Snello](https://github.com/snello-lang/snello#install) first, then build the server and run it:

```sh
git clone https://github.com/Tochemey/larder
cd larder
make build
./larder
```

It listens on `127.0.0.1:6379`, and `redis-cli` and any client library connect to it there.

```
Usage: larder [OPTIONS]

Options:
  -b, --bind <BIND>              the address to listen on; 0.0.0.0 for every one [default: 127.0.0.1]
  -p, --port <PORT>              the port to listen on [default: 6379]
      --unix <UNIX>              the path of a Unix socket to listen on, in place of the address and port
      --shards <SHARDS>          how many shards the keys are spread over, taken up to a power of two [default: 64]
      --idle <IDLE>              close a connection that sends nothing for this long; 0 never
      --log-level <LOG_LEVEL>    the least a line is written at; info when not given [possible values: debug, info, warn, error]
      --log-format <LOG_FORMAT>  the form of a line; text when not given [possible values: text, json]
  -h, --help                     print this help
```

Larder has no password and no TLS: keep it on the loopback address, a private network or a Unix socket. Ctrl-C or `SIGTERM` closes every connection and ends it.

### Performance

Measured against Valkey 9.1 on one machine, with the same clients and commands:

- **Memory.** A key with a 32-byte value takes 58 bytes, where Valkey takes 80.
- **`SET` and `GET` on four cores.** 5.6M and 6.3M a second, where Valkey answers 2.7M and 3.8M with four I/O threads.
- **Sorted sets.** 2.3 times as many `ZSCORE`s and 4 times as many `ZRANK`s.
- **Publish.** A `PUBLISH` to 50 subscribers runs 443K times a second, where Valkey's runs 156K.
- **Where Valkey is ahead.** `GET` on one core, 2.5M a second to Larder's 2.3M, the memory of an idle connection, 3.7 KB to Larder's 9.4 KB, and the CPU a published message costs.

[docs/benchmarks.md](docs/benchmarks.md) has every row, with the machine and the commands.

### Commands

| Group | Commands |
|---|---|
| connection | `PING`, `ECHO`, `QUIT`, `SELECT 0`, `CLIENT SETNAME`, `GETNAME` and `SETINFO`, `RESET` |
| strings | `GET`, `SET` with `NX`, `XX`, `GET`, `EX`, `PX`, `EXAT`, `PXAT` and `KEEPTTL`, `SETNX`, `GETDEL`, `MGET`, `MSET`, `APPEND`, `STRLEN`, `INCR`, `DECR`, `INCRBY`, `DECRBY` |
| keys | `DEL`, `EXISTS`, `EXPIRE` and `PEXPIRE` with `NX`, `XX`, `GT` and `LT`, `TTL`, `PTTL`, `PERSIST`, `TYPE`, `DBSIZE`, `FLUSHALL`, `FLUSHDB` |
| sorted sets | `ZADD` with `NX`, `XX`, `GT`, `LT`, `CH` and `INCR`, `ZINCRBY`, `ZREM`, `ZSCORE`, `ZRANK` with `WITHSCORE`, `ZCARD`, `ZRANGE` by rank with `WITHSCORES` |
| server | `INFO`, `CONFIG GET`, `COMMAND COUNT` and `DOCS` |
| pub/sub | `SUBSCRIBE`, `PSUBSCRIBE`, `SSUBSCRIBE`, `UNSUBSCRIBE`, `PUNSUBSCRIBE`, `SUNSUBSCRIBE`, `PUBLISH`, `SPUBLISH`, `PUBSUB CHANNELS`, `NUMSUB`, `NUMPAT`, `SHARDCHANNELS`, `SHARDNUMSUB` and `HELP` |

Replies and errors are Redis's, word for word. Where Larder differs from Redis:

- `MSET`, `MGET`, `DEL` and `EXISTS` of several keys take each key under its own shard's lock: each key is written or read whole, and another client may see some of the keys written and not yet the others.
- `ZRANGE` takes no `BYSCORE`, `BYLEX`, `REV` or `LIMIT`, and `CONFIG GET` takes a setting's name or `*`, not other patterns.
- An expiry longer than about 292 years is held to 292 years, the longest a Snello duration is.
- There is one database, and nothing is saved to disk.
- A subscriber that does not read is dropped once a write to it is not done within ten seconds, and a publisher may wait that long on it, once. Redis holds up to 32 MiB for such a subscriber and never waits. Once dropped, it is sent nothing more and counted no more; its connection is closed at its next command, when the client closes it, or within a minute.
- A message published while a subscriber runs a batch of commands may come between two of their answers, where Redis runs a client's pipeline with nothing between. Two messages published at once to a connection subscribed to a channel and to a pattern that matches it may come as both messages and then both pattern messages, where Redis sends each message's pair together. Larder runs every connection at once, on every core.

## Using the library

A Snello module requires Larder and imports its two packages:

```sh
snello add larder https://github.com/Tochemey/larder
```

`larder` is the protocol and a framework for servers that speak it, after which a server is a handler of commands:

```go
package main

import "larder"

struct echo impl larder.Handler<()> {}

func (e ref echo) ServeRESP(conn mut larder.Conn<()>, cmd ref larder.Command) {
	match {
		cmd.Is("ping") => conn.WriteString("PONG"),
		cmd.Is("echo") => conn.WriteBulk(cmd.Arg(1) ?? "".Bytes()),
		_ => conn.WriteError("ERR unknown command"),
	}
}

func main() {
	_ = larder.ListenAndServe(":6380", echo{})
}
```

A `PubSub` gives a server Redis's publish and subscribe: its handler hands `SUBSCRIBE` and the like to it, and `PUBLISH` sends to every subscriber of a channel or of a pattern that matches it.

```go
struct broker impl larder.Handler<()> {
	pubsub larder.PubSub
}

func (b ref broker) ServeRESP(conn mut larder.Conn<()>, cmd ref larder.Command) {
	match {
		cmd.Is("subscribe") => b.pubsub.Subscribe(conn, cmd),
		cmd.Is("publish") => conn.WriteInt(b.pubsub.Publish(conn, cmd.Arg(1) ?? "".Bytes(), cmd.Arg(2) ?? "".Bytes())),
		_ => conn.WriteError("ERR unknown command"),
	}
}
```

`larder/store` is the keyspace the server keeps, which a program can use without the network:

```go
import (
	"fmt"
	"larder/store"
	"time"
)

func main() {
	keys := store.New(64)
	_ = keys.Set("name".Bytes(), "ana".Bytes(), store.SetOptions{Expiry: store.After(time.Minute)})

	_ = keys.Get("name".Bytes(), func(value ref []byte) { fmt.Println(value.Text()) })
}
```

`snello doc larder` and `snello doc larder/store` show every function and type. [docs/design.md](docs/design.md) says how Larder is built and why.

## Contributing

Read [CONTRIBUTING.md](CONTRIBUTING.md). Everyone taking part follows the [code of conduct](CODE_OF_CONDUCT.md), and a vulnerability is reported as [SECURITY.md](SECURITY.md) says.
