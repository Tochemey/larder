# Using the library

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

`snello doc larder` and `snello doc larder/store` show every function and type. [design.md](design.md) says how Larder is built and why.
