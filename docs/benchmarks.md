# Larder against Valkey

Larder and Valkey 9.2.2, measured on one machine with the same clients and the same commands. Every figure is the median of three runs, each against a fresh server. The rows Larder loses come first.

## Where Valkey is ahead

| Row | Larder | Valkey 9.2.2 |
|---|---|---|
| `ZADD` into one set, four cores | 381K a second | 444K a second |
| Memory of an idle connection | 9,538 bytes | 3,681 bytes |
| Memory of an idle subscriber, a channel of its own | 15,033 bytes | 4,259 bytes |
| CPU time for 30M `PUBLISH`es to a channel with no subscriber | 21.5 s | 14.8 s |
| CPU time for 4M `PUBLISH`es to 50 subscribers, 200M messages | 34.9 s | 25.9 s |

- **`ZADD`.** A sorted set is one key, written under one lock, so four cores add nothing to it.
- **An idle connection** holds its read buffer, 4,096 bytes, and a page of its task's stack while it waits. Valkey reads into one buffer its clients share. A smaller buffer was tried and slowed `SET` by over a third on one core, so it was not kept.
- **`PUBLISH`.** Larder delivers 2.9 times the messages a second and spends a third more CPU on each: its four cores publish at once and pass the subscribers' output buffers between them, where Valkey copies and writes on one thread.

## Where Larder is ahead

| Row | Larder | Valkey 9.2.2 |
|---|---|---|
| `SET`, four cores | 7.03M a second | 1.82M a second; 2.65M with four I/O threads |
| `GET`, four cores | 11.0M a second | 2.57M a second; 4.13M with four I/O threads |
| `SET`, one core | 3.31M a second | 1.81M a second |
| `GET`, one core | 3.77M a second | 2.53M a second |
| `SET` and `GET`, four cores, slowest 1% of a batch | 31 ms, 41 ms | 172 ms, 129 ms; 162 ms, 89 ms with four I/O threads |
| CPU time for 60M `SET`s and `GET`s on one core | 17.5 s | 28.4 s |
| Memory per key, 1M keys of 32-byte values | 62 bytes | 83 bytes |
| Memory per key, 10M keys of 32-byte values | 59 bytes | 80 bytes |
| Resident memory, 10M keys of 32-byte values | 563 MiB | 776 MiB |
| Peak memory, the `SET` and `GET` run on four cores (1M keys, 512 connections) | 50 MiB | 84 MiB |
| `ZSCORE`, four cores | 2.58M a second | 1.18M a second |
| `ZRANK`, four cores | 1.95M a second | 0.78M a second |
| `ZRANGE 0 99 WITHSCORES`, four cores | 187K a second | 153K a second |
| `PUBLISH` to a channel with no subscriber, four cores | 5.00M a second | 1.97M a second |
| `PUBLISH` to 50 subscribers, four cores | 444K a second, 22.2M messages | 152K a second, 7.6M messages |

- **Four cores.** Larder serves every connection on every core. Its keys are spread over 64 shards, each under its own lock, so two cores rarely wait for each other. Valkey runs its commands on one thread; with `--io-threads 4` it reads and writes on four.
- **One core.** Larder asks the processor to load the keys of a whole batch before it runs the first command, so the waits for memory overlap ([the store](store.md#prefetching-a-batch)).
- **Memory per key.** A key and its value are packed together, with a slot of 5 bytes to find them ([the store](store.md#what-a-key-costs)).
- **`PUBLISH`.** A message is copied into each subscriber's output buffer and written once the publisher's batch is run, so 16 pipelined messages reach a subscriber in one write ([the design](design.md)).

## Level

| Row | Larder | Valkey 9.2.2 |
|---|---|---|
| CPU time for 60M `SET`s and `GET`s on four cores | 27.6 s | 28.4 s; 42.4 s with four I/O threads |
| Peak memory, one sorted set of 865K members | 63 MiB | 62 MiB |

## How far to trust a figure

- **The runs of `SET` and `GET` spread.** Larder's `SET` ran from 6.80M to 7.77M a second on four cores and from 3.08M to 3.59M on one, and its `GET` on one core from 3.30M to 3.98M. A difference of that size between two builds says nothing.
- **The rows of sorted sets and `PUBLISH` are timed to a quarter of a second,** the step in which `valkey-benchmark` sees that such a run has ended. The runs are long enough for that to be 6% at most.
- **The client may be the limit on four cores,** where it has four cores of its own, so Larder's figures there are the least it answers.

## How it was measured

- **Machine:** an Apple M1, four performance and four efficiency cores and 16 GB, macOS 27.2.1, under Docker Desktop's Linux VM: Docker 29.10.2, kernel 7.0.14-linuxkit, eight cores and 10 GB given to the VM.
- **Servers:** Larder built for Linux arm64 by Snello 0.1.0-rc.3 with clang 19.1.7, in Debian 13, run as `larder --bind 0.0.0.0`, 64 shards. Valkey 9.2.2 from the `valkey/valkey:9.2.2` image, run with `--save "" --appendonly no --protected-mode no --maxclients 20000` and `--io-threads 1`, or `4` where a row says so. Each server ran on cores 0–3, or core 0 alone for the one-core rows, with Transparent Huge Pages off for its process, through `prctl(PR_SET_THP_DISABLE)`, since the VM's kernel turns them on for every process and inflates resident memory.
- **Clients:** on cores 4–7, over a Docker network, `valkey-benchmark` being 9.2.2's.
  - `SET` and `GET`: `valkey-benchmark -t set,get -n 30000000 -r 1000000 -P 512 -c 512 --threads 4`. Its latency is a batch's: the time from a batch of 512 commands sent to each reply.
  - Memory per key: `memtier_benchmark` 2.6.1 writing every key once, `--ratio=1:0 --key-pattern=P:P --requests=allkeys -d 32 --pipeline=64` over four connections; the server's resident memory full less its memory empty, divided by the keys.
  - Sorted sets: `valkey-benchmark -r 1000000 -P 16 -c 50 --threads 4` with `ZADD set __rand_int__ member:__rand_int__` two million times, which leaves about 865K members, then `ZSCORE` and `ZRANK` of random members twenty million times each, and `ZRANGE set 0 99 WITHSCORES` one and a half million times.
  - `PUBLISH`: `valkey-benchmark -P 16 -c 50 --threads 4 PUBLISH news hello`, thirty million times to a channel no one has, and four million times to one that 50 connections of `bench/subscribers` read. They counted the messages, and all 200M arrived in every run.
  - Idle connections: `bench/subscribers --connections 10000`, with `--no-subscribe` for connections that send nothing, and `--each` for a subscriber to a channel of its own; the server's resident memory with them less its memory empty, divided by the connections.
- **Server memory and CPU:** read from `/proc` in the server's container, `VmRSS`, `VmHWM`, and the user and system time; memory is in MiB, 1,048,576 bytes.
