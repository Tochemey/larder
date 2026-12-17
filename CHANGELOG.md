# Changelog

Every release of Larder, newest first, in the [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) form.

## v0.1.0-rc.0

### Added

- The server, `larder`: strings, integers, expiry and sorted sets over Redis's protocol, on every core, listening on TCP or a Unix socket.
- Releases for Linux, macOS and Windows, on x86-64 and arm64, and an install script for each system; `larder --version`.
- The package `larder`: Redis's protocol read in place, its replies, and a framework for servers that speak it, `Handler`, `Server`, `Conn`, `DetachedConn` and `ServeMux`.
- The package `larder/store`: a sharded keyspace with expiry, and sorted sets on a B-tree that counts its items.
- Publish and subscribe, Redis's: `PubSub` in the package `larder`, with `MatchPattern`, Redis's glob, and its commands in the server, `SUBSCRIBE`, `PSUBSCRIBE`, `SSUBSCRIBE`, their `UNSUBSCRIBE`s, `PUBLISH`, `SPUBLISH`, `PUBSUB` and `RESET`.
