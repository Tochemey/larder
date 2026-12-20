# How the store works

`larder/store` is the keyspace: every key the server keeps, with its value, its expiry and, for a sorted set, its members. A program embeds it when it wants the store without the network. This page shows its parts, how they connect, and what each command touches; [design.md](design.md) has the rest of Larder.

## The parts

```mermaid
flowchart TD
    Store["Store<br/>a handle every task clones"]
    Shards["shards, 64 by default<br/>each behind its own reader-writer lock"]
    Shard["shard"]
    Table["table<br/>every key of the shard"]
    Deadlines["deadlines<br/>map: key → expiry<br/>only the keys that have one"]
    Sets["sets<br/>map: key → SortedSet<br/>only the keys that hold one"]
    Index["index<br/>8 control bytes a group<br/>+ a 4-byte handle a slot"]
    Blocks["block store<br/>64 KiB chunks<br/>+ a list of large blocks"]
    SortedSet["SortedSet"]
    Members["member store<br/>its own index and block store"]
    Tree["tree<br/>B-tree of (score, member id)<br/>each node counts its items"]

    Store --> Shards --> Shard
    Shard --> Table
    Shard --> Deadlines
    Shard --> Sets
    Table --> Index
    Table --> Blocks
    Index -- "a slot's handle is its block's location" --> Blocks
    Sets --> SortedSet
    SortedSet --> Members
    SortedSet --> Tree
    Tree -- "an item names its member by id" --> Members
```

- **`Store`** is a handle: a clone is the same store, and it can be sent to another task. It holds the shards, 64 by default and always a power of two up to 4096, the seed every key is hashed with, and the clock expiries are read against.
- **A shard** is one lock's worth of the keyspace. Its **table** holds every key, a string's value in the key's own block. Two maps hold what few keys need: the **deadlines** of the keys that expire, and the **sorted sets**, whose blocks hold the key alone.
- **A table** is an **index**, which finds a key's slot, and a **block store**, which holds the key's bytes and its value's packed one after another.
- **A sorted set** is a **member store**, built like a table, which finds a member by its bytes, and a **tree**, which keeps the members in order of score and counts them, for ranks.

## Finding a key

A key is hashed once, with `hash/maphash` under the store's seed, a 64-bit hash drawn when the store is made, so that no client can choose keys that collide. Each part of the hash has one job:

```
 63        57 56                         16 15                0
+------------+-----------------------------+-------------------+
|  tag (7)   |  group: log2 of the index's |  shard: log2 of   |
|            |  groups, from bit 16 up     |  the shards, ≤ 12 |
+------------+-----------------------------+-------------------+
```

```mermaid
flowchart LR
    A["key"] --> B["hash<br/>maphash, store's seed"]
    B --> C["shard<br/>low bits"]
    C --> D["take the shard's lock"]
    D --> E["read the group's<br/>8 control bytes as one word"]
    E --> F{"a byte equal<br/>to the tag?"}
    F -- yes --> G["handle of that slot<br/>→ the block"]
    G --> H{"block's key<br/>equal?"}
    H -- yes --> I["found: flags, key, value"]
    H -- no --> F
    F -- "none, and the group<br/>has an empty slot" --> J["not held"]
    F -- "none, and no empty slot<br/>in the group" --> K["next group,<br/>triangular order"] --> E
```

A lookup costs three reads of memory that depend on each other: the group's control bytes, the slot's handle, and the block. A tag matches one key in 128 by chance, so a key is compared, in its block, almost only where it is the one looked for. The groups are probed in triangular order, which reaches every group.

**A control byte** is `0xFF` for an empty slot, `0x80` for one whose key was taken out, and the key's tag, below `0x80`, for a full one. The index grows to twice its slots before it is seven eighths full, full and taken-out slots counted, and is rebuilt at its size instead when taken-out slots fill a quarter of it or more.

**A handle** is a block's location in 32 bits:

```
 31  30                      16 15                     0
+---+---------------------------+-----------------------+
| 0 |  chunk number             |  offset in the chunk  |    a small block
+---+---------------------------+-----------------------+
| 1 |  place in the list of large blocks                |    a large block
+---+---------------------------------------------------+
```

**A block** is a key and its value, in exactly the bytes they take:

```
+-------+------------+--------------+-----------+-------------+
| flags | key length | value length | key bytes | value bytes |
| 1 B   | varint     | varint       |           |             |
+-------+------------+--------------+-----------+-------------+
  flags: 1 dead, 2 holds a sorted set, 4 has an expiry
```

A key of 10 bytes with a 32-byte value takes a block of 45 bytes and a slot of 5, a control byte and a handle. With the index's empty slots and the chunks' unused room, a key with a 32-byte value costs 58 bytes at ten million keys, as [benchmarks.md](benchmarks.md) measured it.

## Writing a key

```mermaid
flowchart TD
    S["SET key value"] --> F{"key held?"}
    F -- no --> N["new block at the end of the<br/>chunk being filled, or a large block;<br/>its handle into a free slot"]
    F -- yes --> L{"new value the<br/>old one's length?"}
    L -- yes --> O["written over in place"]
    L -- no --> M["new block; the old one<br/>marked dead where it lies"]
    N --> C["compaction step:<br/>move up to 4 live blocks<br/>of the oldest queued chunk"]
    M --> C
```

A block that is replaced or taken out stays where it lies, marked dead, and its chunk counts the live bytes it still holds. The chunks go through these states:

```mermaid
stateDiagram-v2
    [*] --> Filling: opened when the current chunk has no room
    Filling --> Full: next block does not fit
    Full --> Queued: below half its bytes live
    Queued --> Compacting: first in the queue
    Compacting --> Free: no live block left
    Free --> Filling: reused for a new chunk
```

Each write that adds, moves or frees a block moves up to 4 live blocks out of the first queued chunk, looking at no more than 64 blocks, to the chunk being filled, and points their slots at their new places; a value written over in place, and a change of a key's flags, move nothing. So the memory of keys taken out comes back a few blocks a write, with no pause. A block larger than a sixteenth of a chunk, 4 KiB, is a block of its own in the list of large blocks, freed when it dies.

A block store's first chunk starts small and doubles each time it runs out, so a sorted set of a few members takes a few bytes; once it reaches 64 KiB, each next chunk opens whole, since every chunk grown by doubling left the buffers it outgrew behind, a byte a key at ten million keys.

## Expiry

A key with an expiry has the expiring flag in its block and an entry in its shard's deadlines map, its deadline in milliseconds of the store's monotonic clock; a key without one pays nothing. Every read checks the deadline of a key that has the flag, against the store's monotonic clock, so a key past its expiry is gone for every read at once, and taken out by the next write to it.

`Sweep` takes out the keys nobody reads again, walking each shard's deadlines from where it last stopped:

```mermaid
flowchart LR
    A["next 20 keys with an expiry"] --> B["take out those past it"]
    B --> C{"more than a quarter<br/>were past?"}
    C -- "yes, under 16 rounds" --> A
    C -- "no, or 16 rounds done" --> D["next shard"]
```

It never holds a shard's lock for long. The server calls it ten times a second.

## Sorted sets

```mermaid
flowchart TD
    Set["SortedSet"] --> MS["member store"]
    Set --> T["tree"]
    MS --> IDX["index: member bytes → id"]
    MS --> DATA["block store<br/>a block a member:<br/>member bytes, score (8 B), id (4 B)"]
    MS --> LOC["locations: id → block location"]
    T --> NODES["nodes, one slice<br/>up to 31 items a node,<br/>children named by place"]
    NODES --> ITEM["item: score, id<br/>ordered by score, then member bytes"]
    ITEM -- id --> LOC
    IDX -- id --> LOC
```

- **A member is kept once**, in a block of the set's own block store, with its score and its id beside it. Its **id** is its place in the slice of locations, which stays its id while it is a member and goes to the next member once it is taken out.
- **The index** finds a member's id by its bytes, for `ZSCORE`, `ZADD` and `ZREM`; it is the same design as a shard's index, hashed under the set's own seed.
- **The tree** orders the members by score, and by their bytes for equal scores, as Redis orders them; a score that is no number is refused. Its items are a score and an id, sixteen bytes, its comparisons reading a member's bytes through its id. Each node counts the items under it, so a rank, and where a range by rank starts, take time logarithmic in the set's size, the range then walked one member a step. Its minimum degree is 16: a node holds up to 31 items, a few cache lines, and a set of a million members is four levels deep.
- **When a block moves** in a compaction, its id, read from the block's end, points the locations slice at its new place; neither the index nor the tree changes.

A sorted set's key is a block in the shard's table with the sorted flag and no value; the set itself is in the shard's map of sets.

The tree's nodes live in one slice and name their children by place, freed places kept for the next node, so a set is a handful of allocations and no pointers. A node that merges away gives back its items' memory at once, and its place in the slice waits for the next node. Insertion splits a full node on the way down, and removal gives each node it enters an item more than the least, from a sibling or by merging with one, so both are one walk down and never back up; a range is a walk with a stack of places. No walk recurses.

## Kinds of value

A key holds a string, an integer kept as a string as Redis keeps it, or a sorted set. A call on a key of another kind fails with `WrongKind`, which the server answers `WRONGTYPE Operation against a key holding the wrong kind of value`, as Redis does.

- `Get(key, read)` lends the value to `read` with nothing copied: the server's function writes it into the reply, and a program's copies what it keeps.
- `ChangeSorted(key, create, change)` lends a sorted set for changing, under the write lock, so that a `ZADD` of many members is one step for every other task and copies no member it does not keep; `create` says whether a missing key is lent as an empty set, so that a `ZREM` or a `ZADD XX` of a missing key makes no key, and a set left empty takes its key out.
- `Expire(key, d, options)` takes Redis's conditions as `ExpireOptions`, `IfNone`, `IfSet`, `IfLater` and `IfSooner`, each that is set holding, so that `XX` with `GT` or `LT` is one call; a key with no expiry is never later and always sooner, as Redis counts it.

## Who takes which lock

| Call | Lock |
|---|---|
| `Get`, `Length`, `Exists`, `KindOf`, `Remaining`, `ReadSorted` | the key's shard, for reading |
| `Set`, `GetDelete`, `Append`, `Increment`, `Delete`, `Expire`, `Persist`, `ChangeSorted` | the key's shard, for writing |
| `Sweep`, `Clear` | each shard in turn, for writing |
| `Size` | each shard in turn, for reading |
| `PrefetchBucket`, `PrefetchEntry` | the key's shard, for reading, only if no task holds it for writing or waits to; skipped otherwise |

A command takes one shard's lock at a time. A value or a sorted set is lent to a function under the lock, `Get(key, read)` and `ReadSorted(key, read)`, and cannot outlive the call: the compiler refuses a function that keeps it. The function must not call the store, since a task waiting for a lock it holds stops.

## Prefetching a batch

A lookup's three reads of memory wait on each other, about a hundred nanoseconds each when the keys outgrow the caches. Commands pipelined by a client arrive together, so the server starts all their reads before it runs the first command:

```mermaid
sequenceDiagram
    participant C as connection
    participant S as server's Batch
    participant K as store
    participant M as memory
    C->>S: a batch of commands read
    loop every command with a key
        S->>K: PrefetchBucket(key)
        K-->>M: start loading the group's control bytes and handles
    end
    loop every command with a key
        S->>K: PrefetchEntry(key)
        K-->>M: start loading the block of the first matching slot
    end
    C->>C: run the commands, their memory now in the caches
```

`PrefetchBucket` needs only the key's hash; `PrefetchEntry` reads the group the first pass loaded and asks for the block. Neither waits for memory or changes anything. A command with no key, such as `PUBLISH` or `ECHO`, asks for nothing; the server knows which argument is a command's key from its table of commands, the place of the first key the store holds for it, and looks a run of the same command up once. A batch of one command asks for nothing, since there is nothing to overlap. The hook is the framework's: `Handler.Batch` is given each batch before its first command is served.

Measured against the same server without it, both built with Snello 0.1.0-rc.2, 16-byte keys and 3-byte values over a million keys, `redis-benchmark -r 1000000 -P 512 -c 128`:

| | Without | With prefetch |
|---|---|---|
| `SET`, one core | 2.15M a second | 3.74M a second |
| `GET`, one core | 2.50M a second | 4.17M a second |
| `SET`, two cores | 4.49M a second | at least 5.83M a second |
| `GET`, two cores | 5.20M a second | at least 6.54M a second |

On two cores the client was near its limit, so those figures are the least the server answers. Commands sent one at a time, `ZADD` and `ZSCORE` on one key, and `PUBLISH` run as fast with it as without, within the spread between runs, which for commands sent one at a time is about a tenth: a batch of one command, or of one key repeated, has no waits to overlap. Each figure is the median of three runs, the two servers run in turn on the same machine: an Apple M1, 4 performance and 4 efficiency cores, 16 GB, macOS 27.2.1, in Docker 29.10.2's Linux VM (kernel 7.0.14), Debian 13's clang 19.1.7, `redis-benchmark` 8.0.2.

## Where each part is

| File | Holds |
|---|---|
| `store.snello` | `Store`, its shards and its clock |
| `shard.snello` | a shard: its table, its deadlines and sets, and `Sweep`'s walk |
| `table.snello` | a table: its index and its block store together |
| `index.snello` | the index: control bytes, handles, probing and growth |
| `blocks.snello` | the block store: chunks, large blocks, freeing and compaction |
| `strings.snello` | `Get`, `Set` and the commands on a string |
| `keys.snello` | the commands on any key: `Delete`, `Exists`, `Expire`, `KindOf` |
| `sorted.snello` | `SortedSet` and the store's sorted-set calls |
| `members.snello` | a sorted set's member store |
| `tree.snello` | a sorted set's tree that counts its items |
| `prefetch.snello` | `PrefetchBucket` and `PrefetchEntry` |
| `failure.snello` | `Failure`, the store's refusals, in Redis's words |

## Why it is built this way

**Shards.** The spike that came before Larder, a Snello server answering `SET` and `GET` from many connections, lost its throughput to one lock over the keyspace. Shards, each under its own lock, let connections on different cores rarely meet; a key's shard comes from the hash its table uses, so a key is hashed once a command.

**A table of Larder's own.** A slot that held a slice, 24 bytes for the block's pointer, length and capacity, and 8 more for the key's length and kind, made the slots 55 bytes of the 103 a key cost at ten million keys, the whole of the distance to Valkey's 96. A slot is now a control byte and a 4-byte location, in the Swiss table's design, and the key and its value are packed into the shard's own block store, as memcached's slabs and Garnet's log pack theirs, with no allocator's size class to round up to.

**Compaction a few blocks at a time.** Freeing a block where it lies and moving a few live ones per write returns memory without the pause a whole rebuild under the shard's lock would cause. A value written over one of its own length is written in place, so a key written again and again leaves nothing behind.

**What a slot does not hold.** Deadlines and sorted sets are few, so each lives in a map of its own and a slot pays nothing for them.

**Expiry.** Checking a deadline on every read makes a key past it gone at once; the incremental sweep, Redis's active expiry, takes out the keys nobody reads again without holding a lock for long.

**Sorted sets.** Redis and Valkey order a sorted set by a skip list; Dragonfly measured its B+ tree at 2 to 3 bytes of overhead per entry against the skip list's 37, since a node holds many entries. Snello's `btree` keeps order and no counts, so the store has its own tree, which counts, for ranks. A tree that held each member's bytes in its items, beside a map from member to score, kept every member twice, as Snello's maps hold their own keys, where Redis 7 shares one string between its two: a set of 865K members took 154 MiB against Valkey's 84; kept once, it takes 66 MiB. A set that shrank keeps the slice of nodes of its largest size, a few bytes for each member it once had, as its index keeps its slots, until it is emptied and its key goes: giving it back would mean rebuilding the tree under the shard's lock.

**Prefetching.** Valkey 8.0's memory access amortization starts the reads of a pipelined batch's keys before it runs the batch; the store's two calls are the stages of that design, the bucket and the entry, and `simd.Prefetch` is the processor's instruction. A prefetch takes the shard's lock only if it is free, since a hint is not worth a wait.
