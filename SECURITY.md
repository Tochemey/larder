# Security policy

## Reporting a vulnerability

Report a vulnerability privately, never in a public issue: on the repository's **Security** tab choose **Report a vulnerability**, or use [the form](https://github.com/Tochemey/larder/security/advisories/new). Say what you found, how to reproduce it, and what it lets an attacker do.

The fix is made in private, released, and then published in an advisory that names you unless you ask otherwise.

## What counts

- **What a client can do to the server**: a crash, a panic, a hang, or memory or time past the bounds Larder sets, caused by what a client sends. The bounds are a bulk string of 512 MB, an array of 1,048,576 elements and a line of 64 KB.
- **A memory-safety hole.** Larder is Snello alone and binds no C, so a hole is the compiler's: report it to [Snello](https://github.com/snello-lang/snello/security/advisories/new), with the code that shows it.

These are not vulnerabilities: Larder has no password and no TLS, so anyone who reaches its port can read and change every key. It listens on the loopback address unless told otherwise; keep it off networks you do not trust.

## Versions that get fixes

Larder has no release yet. Once it has, its latest release gets fixes.
