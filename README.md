# Larder

<p>
  <a href="https://github.com/Tochemey/larder/actions/workflows/test.yml"><img alt="Tests" src="https://img.shields.io/github/actions/workflow/status/Tochemey/larder/test.yml?label=tests"></a>
  <a href="https://github.com/snello-lang/snello"><img alt="Written in Snello" src="https://img.shields.io/badge/written%20in-Snello-2563EB"></a>
  <a href="LICENSE"><img alt="License" src="https://img.shields.io/github/license/Tochemey/larder?label=license"></a>
</p>

Larder is an in-memory data store that speaks Redis's protocol, so any Redis client talks to it. It runs commands on every core, has no garbage collector to pause it, and is one small binary. It is written in [Snello](https://github.com/snello-lang/snello), and is also a library for servers of your own.

## Install

Linux and macOS:

```sh
curl -fsSL https://raw.githubusercontent.com/Tochemey/larder/main/release/install.sh | sh
```

Windows, in PowerShell:

```powershell
irm https://raw.githubusercontent.com/Tochemey/larder/main/release/install.ps1 | iex
```

Nothing else is needed: the binary runs without Snello. It is supported on macOS 14.4, Windows 10, and Linux with kernel 5.4 and glibc 2.34, such as Ubuntu 22.04, Debian 12 and RHEL 9, or later. The archives are on the [releases page](https://github.com/Tochemey/larder/releases).

## Run

`larder` starts the server on `127.0.0.1:6379` and runs until Ctrl-C:

```sh
larder
```

From another terminal, use any Redis client:

```sh
redis-cli set greeting hello
redis-cli get greeting
```

Options change how it starts, such as another port:

```sh
larder --port 7000
```

`larder --help` prints every option and exits, without starting the server.

Nothing is saved to disk, and there is no password and no TLS: keep it on the loopback address, a private network or a Unix socket.

Strings, integers, expiry, sorted sets, and publish and subscribe are there, with Redis's replies and errors word for word. [Commands](docs/commands.md) lists them and says where Larder differs.

## Speed

Against Valkey 9.2.2 on one machine, four cores, the same clients:

| | Larder | Valkey 9.2.2 |
|---|---|---|
| `SET` | 7.0M a second | 2.6M a second, four I/O threads |
| `GET` | 11.0M a second | 4.1M a second, four I/O threads |
| `PUBLISH` to 50 subscribers | 444K a second | 152K a second |
| Memory of a key with a 32-byte value | 59 bytes | 80 bytes |
| Memory of an idle connection | 9.5 KB | 3.7 KB |

Valkey is ahead at adding to a sorted set, and holds an idle connection in less memory. [Benchmarks](docs/benchmarks.md) has every row, those Larder loses first.

## Build from source

With [Snello](https://github.com/snello-lang/snello#install) 0.1.0-rc.2 or later, on the same systems:

```sh
git clone https://github.com/Tochemey/larder
cd larder
make build
```

## More

- [Using the library](docs/library.md): a server of your own, or the store without the network.
- [Design](docs/design.md): how Larder is built, and why; [the store](docs/store.md), with diagrams of its parts.
- [Contributing](CONTRIBUTING.md), the [code of conduct](CODE_OF_CONDUCT.md), and how to [report a vulnerability](SECURITY.md).
