# Instructions for AI agents

This file is read by coding agents working in this repository. Larder is an in-memory data store that speaks Redis's protocol, written in Snello, and the library it is built from: a server people run, and packages a Snello program imports.

## Read first

1. [docs/design.md](docs/design.md): what each part is and why. The code follows it; when they disagree, report it, and do not silently change either.
2. [CONTRIBUTING.md](CONTRIBUTING.md): what a change needs.
3. Snello's [AGENTS.md](https://github.com/snello-lang/snello/blob/main/AGENTS.md) and [chapter 27 of its book](https://github.com/snello-lang/snello/blob/main/_docs/book/27-writing-snello.md): the language and how its code is written.

## How work is done here

- **One slice at a time.** Land one small, runnable, tested piece, explain it, and stop so the owner can read it.
- **Snello alone.** No C and no function without a body. A capability the standard library lacks is reported to the owner, to be added to Snello in an issue of its own, not worked around here.
- **Redis's answers.** A command replies as Redis does, its errors word for word, and is tested over a connection.
- **Never a panic** on a client's input or a caller's, and no recursion on a path a task runs.
- **Measured** against `main` and Valkey before any claim of speed, the machine named.
- **Layout.** Constants at the top of a file, then each struct followed by its methods, exported first, then the free functions. Full words for names. A test file beside every implementation file. `make fmt` before every commit.
- **No AI authorship.** No tool, model or bot credited as an author anywhere: no `Co-Authored-By` trailer, no "Generated with" footer.
- **Do not commit or push**, and do not open an issue or a pull request, without the owner's word for that step.

## Commands

```
make build    # the server, ./larder
make test     # snello test over every package with tests
make check    # snello check over every package, and snello fmt -l
make fmt      # snello fmt over every Snello file
```

## Layout

| Path | Contents |
|---|---|
| `*.snello` | Package `larder`: the protocol, its parser and its replies, the framework of a server, `Handler`, `Server`, `Conn` and `ServeMux`, and publish and subscribe, `PubSub` |
| `store/` | Package `larder/store`: the keyspace, its shards, strings, expiry and sorted sets on a B-tree that counts its items |
| `cmd/larder/` | The server: its command line, its table of commands, and each command, a file for each group |
| `bench/` | The benchmark's own clients, `subscribers` and `publishers`, each a program with its tests |
| `docs/design.md` | The design |
| `docs/store.md` | How the store works: its parts, with diagrams, what each command touches, and why |
| `docs/commands.md` | The commands the server answers, and where it differs from Redis |
| `docs/library.md` | The two packages, for a program that imports them |
| `docs/benchmarks.md` | Larder against Valkey, every row with the machine and the commands, the rows Larder loses first |
| `release/` | `build.sh` packs the server for the machine it runs on, `smoke.sh` checks that a binary answers, `notes.sh` writes the release notes, and `install.sh` and `install.ps1` are the one-line installs, served from `main` |
| `.github/workflows/` | `release.yml` builds, checks and publishes the server for each platform on a tag; `test.yml` installs the Snello release `SNELLO_VERSION` names, the least Larder runs on, and runs `make check`, `make test` and `make build`; `commitlint.yml` and `pr-title-checker.yml` hold commits and titles to Conventional Commits |
