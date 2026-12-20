# Larder against Valkey

Larder and Valkey 9.1, measured on one machine with the same clients and the same commands. Every figure is the median of three runs, each against a fresh server. The rows Larder loses come first.

## Where Valkey is ahead

| Row | Larder | Valkey 9.1 |
|---|---|---|
| `GET`, one core | 2.29M a second | 2.52M a second |
| `SET` and `GET`, one core, median reply time of a batch | 115 ms, 106 ms | 105 ms, 91 ms |
| `GET`, one core, slowest 1% of a batch | 137 ms | 121 ms |
| CPU time for the same 20M `SET`s and `GET`s on four cores | 12.5 s | 9.5 s |
| Memory of an idle connection | 9,439 bytes | 3,697 bytes |
| Memory of an idle subscriber, a channel of its own | 14,930 bytes | 4,250 bytes |
| CPU time for 2M `PUBLISH`es to a channel with no subscriber | 1.65 s | 1.05 s |
| CPU time for 2M `PUBLISH`es to 50 subscribers, 100M messages | 17.0 s | 12.6 s |

- **`GET` on one core.** Larder's `SET` and `GET` run at nearly one rate, so what a batch costs, its read, its task's turn and its write, weighs more than the command; Valkey's `GET` writes a value it does not copy.
- **CPU on four cores.** Larder answers the 20M commands in a third of Valkey's time and spends more CPU doing so, on four cores where Valkey's commands run on one.
- **An idle connection** holds its read buffer, 4,096 bytes, while it waits, and its task with the stack it has touched. A minimal Snello program that holds a connection in a task takes 4,781 bytes for one with a 16-byte buffer, where Go's takes 3,634. Valkey reads into one buffer its clients share. A buffer that starts at 512 bytes takes 3,600 bytes off a connection and `SET` on one core from 2.27M to 1.43M a second, so the buffer stays.
- **`PUBLISH`.** Larder delivers 2.8 times the messages a second and spends a third more CPU on each: a publish takes each subscriber's lock to copy the message in, and a flush takes a second lock for the write, on four cores that pass those output buffers between them, where Valkey copies and writes on one thread. An output buffer with one lock, held across the write, ran 666K a second at 11.4 s of CPU, and let one subscriber that reads nothing hold up publishers to other channels, so it was not kept. To no subscriber, Larder answers 2.5 times as many a second and spends more CPU on them, as it does on `SET` and `GET`.

## Where Larder is ahead

| Row | Larder | Valkey 9.1 |
|---|---|---|
| Memory per key, 1M keys of 32-byte values | 61 bytes | 82 bytes |
| Memory per key, 10M keys of 32-byte values | 58 bytes | 80 bytes |
| Resident memory, 10M keys of 32-byte values | 562 MiB | 776 MiB |
| Peak memory, the `SET`/`GET` run (about 1M keys, 512 connections) | 49 MiB | 85 MiB |
| Peak memory, one sorted set of 865K members | 66 MiB | 78 MiB |
| `SET`, one core | 2.21M a second | 1.86M a second |
| `SET`, one core, slowest 1% of a batch | 141 ms | 169 ms |
| CPU time for the same 20M `SET`s and `GET`s on one core | 9.0 s | 9.4 s |
| `SET`, four cores | 5.60M a second | 1.79M a second; 2.67M with four I/O threads |
| `GET`, four cores | 6.32M a second | 2.55M a second; 3.82M with four I/O threads |
| `SET` and `GET`, four cores, slowest 1% of a batch | 39 ms, 46 ms | 167 ms, 122 ms; 156 ms, 103 ms with four I/O threads |
| `ZADD` into one set, four cores | 381K a second | 380K a second |
| `ZSCORE`, four cores | 2.66M a second | 1.14M a second |
| `ZRANK`, four cores | 2.00M a second | 0.50M a second |
| `ZRANGE 0 99 WITHSCORES`, four cores | 159K a second | 133K a second |
| `PUBLISH` to a channel with no subscriber, four cores | 3.98M a second | 1.60M a second |
| `PUBLISH` to 50 subscribers, four cores | 443K a second, 22.2M messages | 156K a second, 7.8M messages |
| `PUBLISH` to 50 subscribers, slowest 1% of a batch | 6.1 ms | 6.3 ms |

A key costs its bytes and a few more: its key and value packed into a block store of its shard's own, a byte of flags and two lengths before them, with no allocator's class to round up to, and a slot of four bytes beside its control byte. A key is hashed once, by `hash/maphash` under the store's seed, which chooses its shard and its slot. Larder serves every connection on every core, its keys spread over 64 shards, each under its own lock. Valkey runs its commands on one thread, so its four-core figures with one I/O thread are its one-core figures; with `--io-threads 4` it reads and writes on four, answers half again as many commands, and takes 20.0 s of CPU and 117 MiB for the run. The runs of `SET` spread over several percent on this machine, one core from 2.19M to 2.39M a second and four from 5.44M to 5.91M, so a difference of that size between two builds is not one this measure tells apart.

A publisher writes its subscribers' sockets itself: a `PUBLISH` copies the message into each subscriber's output buffer, and the connection writes those output buffers to their sockets once its batch of commands is run, so a pipeline of 16 reaches a subscriber in one write and no other task is started for it ([the design](design.md)). Four cores publish at once, where Valkey publishes on one thread.

A sorted set keeps each member once, in a block store of the set's own, its score and an id beside it; the tree's items are a score and the member's id, and an index finds a member's id by its bytes ([the design](design.md)). A sorted set is one key, so its reads take one shard's read lock, which four cores share, and a rank is found in time logarithmic in the set's size, in a tree that counts its items; `ZADD` is one key's write, under one shard's lock, so four cores add nothing to it.

## How it was measured

- **Machine:** an Apple M1, eight cores and 16 GB, macOS 27.2.1, under Docker Desktop's Linux VM: Docker 29.8.2, kernel 7.0.14-linuxkit, eight cores and 10 GB given to the VM.
- **Servers:** Larder built for Linux arm64 by Snello built from its development branch, in `debian:trixie-slim`, run as `larder --bind 0.0.0.0`, 64 shards. Valkey 9.1.4 from the `valkey/valkey:9.1` image, run with `--save "" --appendonly no --protected-mode no --maxclients 20000` and `--io-threads 1`, or `4` where a row says so. Each server ran on cores 0–3, or core 0 alone for the one-core rows, with Transparent Huge Pages off for its process, through `prctl(PR_SET_THP_DISABLE)`, since the VM's kernel turns them on for every process and inflates resident memory.
- **Clients:** on cores 4–7, over a Docker network.
  - `SET` and `GET`: `valkey-benchmark -t set,get -n 10000000 -r 1000000 -P 512 -c 512 --threads 4`. Its latency is a batch's: the time from a batch of 512 commands sent to each reply.
  - Memory per key: `memtier_benchmark` 2.6.1 writing every key once, `--ratio=1:0 --key-pattern=P:P --requests=allkeys -d 32 --pipeline=64` over four connections, keys `memtier-1` to `memtier-10000000`; the server's resident memory full less its memory empty, divided by the keys.
  - Sorted sets: `valkey-benchmark -r 1000000 -P 16 -c 50 --threads 4` with `ZADD set __rand_int__ member:__rand_int__` two million times, which leaves about 865K members, then `ZSCORE` of random members two million times, `ZRANK` ten million times, and `ZRANGE set 0 99 WITHSCORES` two hundred thousand times.
  - `PUBLISH`: `valkey-benchmark -P 16 -c 50 --threads 4 -n 2000000 PUBLISH news hello`, to a channel no one has, and to one 50 connections of `bench/subscribers` are subscribed to and read, which counts the messages it is sent, 100M.
  - Idle connections: `bench/subscribers --connections 10000`, with `--no-subscribe` for connections that send nothing, and `--each` for a subscriber to a channel of its own; the server's resident memory with them less its memory empty, divided by the connections.
- **Server memory and CPU:** read from `/proc` in the server's container, `VmRSS`, `VmHWM`, and the user and system time; memory is in MiB, 1,048,576 bytes.
