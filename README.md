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
- **Sorted sets on a B-tree** that counts its items, so a rank and a range by rank take time logarithmic in the set's size.

## Running the server

Larder is built with Snello 0.1.0-beta.1 and `clang`:

```sh
curl -fsSL https://raw.githubusercontent.com/snello-lang/snello/main/release/install.sh | SNELLO_VERSION=0.1.0-beta.1 sh
git clone https://github.com/Tochemey/larder
cd larder
make build
./larder
```

It listens on `127.0.0.1:6379`, and `redis-cli` and any client library connect to it there.

```
Usage: larder [OPTIONS]

Options:
  -b, --bind <BIND>      the address to listen on; 0.0.0.0 for every one [default: 127.0.0.1]
  -p, --port <PORT>      the port to listen on [default: 6379]
      --unix <UNIX>      the path of a Unix socket to listen on, in place of the address and port
      --shards <SHARDS>  how many shards the keys are spread over, taken up to a power of two [default: 64]
      --idle <IDLE>      close a connection that sends nothing for this long; 0 never
  -h, --help             print this help
```

Larder has no password and no TLS: keep it on the loopback address, a private network or a Unix socket. Ctrl-C or `SIGTERM` closes every connection and ends it.

### Commands

| Group | Commands |
|---|---|
| connection | `PING`, `ECHO`, `QUIT`, `SELECT 0`, `CLIENT SETNAME`, `GETNAME` and `SETINFO` |
| strings | `GET`, `SET` with `NX`, `XX`, `GET`, `EX`, `PX`, `EXAT`, `PXAT` and `KEEPTTL`, `SETNX`, `GETDEL`, `MGET`, `MSET`, `APPEND`, `STRLEN`, `INCR`, `DECR`, `INCRBY`, `DECRBY` |
| keys | `DEL`, `EXISTS`, `EXPIRE` and `PEXPIRE` with `NX`, `XX`, `GT` and `LT`, `TTL`, `PTTL`, `PERSIST`, `TYPE`, `DBSIZE`, `FLUSHALL`, `FLUSHDB` |
| sorted sets | `ZADD` with `NX`, `XX`, `GT`, `LT`, `CH` and `INCR`, `ZINCRBY`, `ZREM`, `ZSCORE`, `ZRANK` with `WITHSCORE`, `ZCARD`, `ZRANGE` by rank with `WITHSCORES` |
| server | `INFO`, `CONFIG GET`, `COMMAND COUNT` and `DOCS` |

Replies and errors are Redis's, word for word. Where Larder differs from Redis:

- `MSET`, `MGET`, `DEL` and `EXISTS` of several keys take each key under its own shard's lock: each key is written or read whole, and another client may see some of the keys written and not yet the others.
- `ZRANGE` takes no `BYSCORE`, `BYLEX`, `REV` or `LIMIT`, and `CONFIG GET` takes a setting's name or `*`, not other patterns.
- An expiry longer than about 292 years is held to 292 years, the longest a Snello duration is.
- There is one database, and nothing is saved to disk.
- Publish and subscribe are not there yet: they wait for Snello's `net` to split a connection into its two directions, [snello-lang/snello#249](https://github.com/snello-lang/snello/issues/249).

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
