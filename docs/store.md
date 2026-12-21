# How the store works

The store is the part of Larder that holds the data: every key, its value and its expiry. It is the package `larder/store`, and a program can use it without the server. This page explains how it finds, writes and removes a key, and why it is built that way. [design.md](design.md) covers the rest of Larder.

## The idea

Three choices explain most of the store:

- **Many small stores, not one big one.** The keys are divided among 64 **shards**, each with its own lock, so two cores rarely wait for each other.
- **Keys and values are packed together.** They lie one after another in large pieces of memory, with nothing wasted between them.
- **A key pays only for what it uses.** Few keys have an expiry or hold a sorted set, so those live in maps of their own.

```mermaid
flowchart TD
    Store["Store"] --> Shard["shard, 64 of them<br/>each with its own lock"]
    Shard --> Index["index<br/>where each key is"]
    Shard --> Blocks["blocks<br/>the keys and their values"]
    Shard --> Deadlines["deadlines<br/>only the keys that expire"]
    Shard --> Sets["sorted sets<br/>only the keys that hold one"]
    Index -- "location" --> Blocks
```

The words used below:

| Word | Meaning | In the code |
|---|---|---|
| **shard** | one part of the keys, with its own lock | `shard` in `shard.snello` |
| **block** | one key and its value, packed | the bytes `writeBlock` writes, in `blocks.snello` |
| **chunk** | 64 KiB of memory, filled with blocks from start to end | one of `blockStore.chunks` |
| **location** | where a block is: the number of its chunk and its place in it, in 4 bytes | the `u32` that `allocate` returns |
| **index** | the table that gives a key's location | `index` in `index.snello` |
| **slot** | one place in the index: a location and a tag | the same place in `index.handles` and `index.control` |
| **tag** | 7 bits of the key's hash, kept in 1 byte beside the location | a byte of `index.control` |

The code calls a slot's 4 bytes a *handle* and not a location, because a sorted set uses the same index to hold its members' ids.

## Finding a key

1. **Hash the key**, once. The last bits of the hash choose the shard, the middle ones where to look in its index, and the first seven are the tag.
2. **Take the shard's lock.**
3. **Compare tags.** The index is read eight slots at a time, and the eight tags are compared at once.
4. **Compare the key.** A slot with the right tag gives a location, and the key in that block is compared with the one looked for. A wrong key has the same tag only once in 128 times.
5. **Go on or stop.** If the eight slots hold no match and one of them is empty, the key is not there. Otherwise the next eight are read.

The hash uses a random seed drawn when the store is made, so a client cannot choose keys that all land in the same place.

The index follows the design known as the Swiss table. It grows before it is seven eighths full.

## What a block looks like

A block is one key and its value, written as plain bytes with nothing between them. After `SET name ana`, the block is these 10 bytes:

```
+-------+------------+--------------+---------------+-----------+
| flags | key length | value length | key           | value     |
|   0   |     4      |      3       | n  a  m  e    | a  n  a   |
+-------+------------+--------------+---------------+-----------+
  1 byte    1 byte       1 byte         4 bytes        3 bytes
```

- **The flags** say whether the block is dead, whether the key has an expiry, and whether it holds a sorted set. A sorted set's block has no value: the set is in the shard's map.
- **The lengths** say where the key and the value end. Each takes 1 byte up to 127, and more bytes only when it is longer.

A chunk is blocks, one after another. A location is the number of the chunk and the place where the block starts:

```
chunk 7
+-----------+-----------------+--------+------------------------+
| name, ana | city, Lyon      | (dead) | free ...               |
+-----------+-----------------+--------+------------------------+
^           ^
place 0     place 10
```

Here the location of `city` is chunk 7, place 10.

### What a key costs

A key of 10 bytes with a value of 32 takes a block of 45 bytes and a slot of 5. With the empty slots and the room left in chunks, a key with a 32-byte value costs about 59 bytes in a store of ten million ([benchmarks.md](benchmarks.md)).

An earlier version kept a pointer and lengths in each slot. A slot took 55 of the 103 bytes a key cost, which is why a slot now holds only a location and a tag.

## Writing a key

- **A new key** gets a block at the end of the chunk being filled, and a slot.
- **A new value of the same length** is written over the old one.
- **A new value of another length** gets a new block. The old block is marked dead and stays where it is.
- **A deleted key** has its block marked dead and its slot freed.

A block larger than 4 KiB gets memory of its own, which is given back as soon as the block dies.

### Getting memory back

Dead blocks leave holes. When less than half of a chunk is still in use, the chunk waits in a queue to be emptied: its live blocks are moved to the chunk being filled, and its memory is used again.

This is done a little at a time. Each write that adds, moves or removes a block moves at most 4 others, so no write waits long. Emptying whole chunks at once would hold the shard's lock and stop every client that needs it.

## Expiry

A key that expires has its deadline in its shard's map of deadlines. It leaves memory in one of two ways:

- **When it is used.** Every command checks the deadline, so an expired key is gone for everyone at the same moment. The next write to it removes it.
- **When nobody uses it.** Ten times a second the server calls `Sweep`, which looks at 20 keys with a deadline in each shard and removes the expired ones. If more than a quarter had expired it looks at 20 more, up to 16 times, so it never holds a lock for long.

Deadlines are measured on a clock that only moves forward, so changing the machine's time expires nothing.

## Sorted sets

A sorted set must answer two questions quickly: what is this member's score, and which members come first? It has a part for each:

```mermaid
flowchart LR
    Name["a member's name"] --> Index["index"]
    Index -- "id" --> Members["members<br/>name and score, packed in blocks"]
    Tree["tree<br/>in order of score"] -- "id" --> Members
```

- **The members** are kept in blocks, as keys are, and found by an index of the same design. Each has a number, its **id**.
- **The tree** keeps the ids in order of score, and by name for equal scores, as Redis does. It is a B-tree: each node holds up to 31 members, so a set of a million is at most five levels deep.
- **Each node counts the members below it,** so a member's rank is found by adding a few counts on the way down, not by walking the set.

The tree holds ids and not names, so a name is kept once. Keeping it in both parts made a large set take more than twice the memory.

A set that shrinks keeps some memory of its largest size until it is emptied, which removes its key.

## Locks

A command holds one shard's lock at a time. Readers share a lock; a writer has it alone.

| Call | Lock |
|---|---|
| `Get`, `Length`, `Exists`, `KindOf`, `Remaining`, `ReadSorted` | the key's shard, for reading |
| `Set`, `GetDelete`, `Append`, `Increment`, `Delete`, `Expire`, `Persist`, `ChangeSorted` | the key's shard, for writing |
| `Size` | each shard in turn, for reading |
| `Sweep`, `Clear` | each shard in turn, for writing |

`Get`, `ReadSorted` and `ChangeSorted` do not copy. They take a function and lend it the value while the lock is held:

- **The value cannot be kept** after the function returns. The compiler refuses a program that tries.
- **The function must not call the store.** It would wait for a lock its own task holds, and the program would panic.

## Prefetching a batch

When the keys do not fit in the processor's caches, finding one means waiting for memory, about a tenth of a microsecond each time. A client that sends many commands together lets the store do that waiting for all of them at once.

Before it runs a batch, the server asks the processor to start loading, for every key, first its slots with `PrefetchBucket` and then its block with `PrefetchEntry`. By the time the commands run, their memory has arrived. Valkey does the same.

These calls are only hints. They change nothing, and they skip a shard that is being written, since a hint is not worth a wait.

| One core | Without | With |
|---|---|---|
| `SET` | 2.15M a second | 3.74M a second |
| `GET` | 2.50M a second | 4.17M a second |

Commands sent one at a time gain nothing, since there is nothing to wait for together. *Median of three runs on an Apple M1 with 16 GB, in Docker on macOS 27.2.1, Larder built with Snello 0.1.0-rc.2; `redis-benchmark` 8.0.2 with `-r 1000000 -P 512 -c 128`.*

## Where to find it in the code

| File | Holds |
|---|---|
| `store.snello` | `Store`: the shards, `Size`, `Clear`, `Sweep` |
| `shard.snello` | one shard: its table, deadlines and sorted sets |
| `table.snello` | the index and the blocks of a shard, together |
| `index.snello` | the index: tags, slots and growth |
| `blocks.snello` | the blocks and chunks, and getting memory back |
| `strings.snello` | `Get`, `Set` and the other calls on strings |
| `keys.snello` | `Delete`, `Exists`, `Expire` and the other calls on any key |
| `sorted.snello` | `SortedSet`, `ReadSorted` and `ChangeSorted` |
| `members.snello` | the members of a sorted set |
| `tree.snello` | the tree of a sorted set |
| `prefetch.snello` | `PrefetchBucket` and `PrefetchEntry` |
| `failure.snello` | the errors, in Redis's words |
