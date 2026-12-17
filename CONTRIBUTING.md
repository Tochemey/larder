# Contributing to Larder

Thank you for helping. This page says how a change is made and what it needs to be accepted.

## Before you start

Open an issue, or comment on one, before starting work that is more than a small fix, so that the change is agreed before it is written. Larder's design is [docs/design.md](docs/design.md): a change that departs from it changes the document in the same pull request, and says why.

## Setting up

Larder needs Snello, at least the version [snello.mod](snello.mod) names, and `clang`, which `snello doctor` checks. [Install Snello](https://github.com/snello-lang/snello#install) as its own page says, then:

```sh
git clone https://github.com/Tochemey/larder
cd larder
make test
```

The Makefile's targets:

```
make build    # the server, ./larder
make test     # snello test, over every package with tests
make check    # snello check over every package, and snello fmt's layout over every file
make fmt      # lay out every Snello file with snello fmt
```

`SNELLO` names the compiler when it is not `snello` on the path: `make test SNELLO=../snello/bin/snello`.

## What a change needs

- **Tests.** Every `.snello` file has its tests in a `_test.snello` file beside it; a fix comes with the test that failed without it. A command of the server is tested over a connection, its replies compared with Redis's byte for byte.
- **Redis's behavior.** A command answers as Redis answers, its errors word for word; where Larder differs, [docs/commands.md](docs/commands.md) says so.
- **Never a panic** on what a client sends or a program passes: a value that may be missing is an option, an operation that may fail returns a `Result`.
- **No recursion** on a path a connection's task runs, since it would give every task a large stack: a tree is walked with a stack of its own.
- **Measured.** A change made for speed shows its numbers against `main` and against Valkey, on the same machine, named with its system and compilers, and [docs/benchmarks.md](docs/benchmarks.md) is updated when a row changes, the rows Larder loses first.
- **The style** is Snello's: [chapter 27 of its book](https://github.com/snello-lang/snello/blob/main/_docs/book/27-writing-snello.md). Constants at the top of a file, each struct followed by its methods, exported before unexported, names in full words, and `make fmt` before every commit. Every `.snello` file starts with the license header.

## Releases

A release is a tag that a maintainer pushes. First, in a pull request, the version in `cmd/larder/info.snello` is raised. Once it is merged, the tag `vX.Y.Z` on `main` starts the [release workflow](.github/workflows/release.yml), which builds the server on each platform with `release/build.sh`, checks that each answers a client with `release/smoke.sh`, writes the release notes with `release/notes.sh`, publishes, and installs what it published with the two install scripts. The notes are the version's section of `CHANGELOG.md`, `## vX.Y.Z`, when there is one, and otherwise the commits since the last tag, so a commit's subject is written for whoever reads them. A version with a hyphen, `0.1.0-rc.0`, is published as a pre-release. Started by hand from the Actions tab, it does all of that, shows the notes in the run's summary, and publishes nothing.

## Commits and pull requests

A commit message and a pull request's title are [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/): `type(scope)!: subject`, the type one of `feat`, `fix`, `docs`, `test`, `ci`, `chore`, `refactor`, `perf` or `revert`, the subject in lower case without a period, and a body after a blank line that says what changed and why. CI checks both.

You are the author of what you submit and answer for every line of it in review. Do not credit an AI tool, model or bot as an author anywhere: no `Co-Authored-By` trailer, no "Generated with" footer.

Contributors working with AI tools also follow [AGENTS.md](AGENTS.md).
