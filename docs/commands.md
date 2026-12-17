# Commands

| Group | Commands |
|---|---|
| connection | `PING`, `ECHO`, `QUIT`, `SELECT 0`, `CLIENT SETNAME`, `GETNAME` and `SETINFO`, `RESET` |
| strings | `GET`, `SET` with `NX`, `XX`, `GET`, `EX`, `PX`, `EXAT`, `PXAT` and `KEEPTTL`, `SETNX`, `GETDEL`, `MGET`, `MSET`, `APPEND`, `STRLEN`, `INCR`, `DECR`, `INCRBY`, `DECRBY` |
| keys | `DEL`, `EXISTS`, `EXPIRE` and `PEXPIRE` with `NX`, `XX`, `GT` and `LT`, `TTL`, `PTTL`, `PERSIST`, `TYPE`, `DBSIZE`, `FLUSHALL`, `FLUSHDB` |
| sorted sets | `ZADD` with `NX`, `XX`, `GT`, `LT`, `CH` and `INCR`, `ZINCRBY`, `ZREM`, `ZSCORE`, `ZRANK` with `WITHSCORE`, `ZCARD`, `ZRANGE` by rank with `WITHSCORES` |
| server | `INFO`, `CONFIG GET`, `COMMAND COUNT` and `DOCS` |
| pub/sub | `SUBSCRIBE`, `PSUBSCRIBE`, `SSUBSCRIBE`, `UNSUBSCRIBE`, `PUNSUBSCRIBE`, `SUNSUBSCRIBE`, `PUBLISH`, `SPUBLISH`, `PUBSUB CHANNELS`, `NUMSUB`, `NUMPAT`, `SHARDCHANNELS`, `SHARDNUMSUB` and `HELP` |

Replies and errors are Redis's, word for word. Where Larder differs from Redis:

- `MSET`, `MGET`, `DEL` and `EXISTS` of several keys take each key under its own shard's lock: each key is written or read whole, and another client may see some of the keys written and not yet the others.
- `ZRANGE` takes no `BYSCORE`, `BYLEX`, `REV` or `LIMIT`, and `CONFIG GET` takes a setting's name or `*`, not other patterns.
- An expiry longer than about 292 years is held to 292 years, the longest a Snello duration is.
- There is one database, and nothing is saved to disk.
- A subscriber that does not read is dropped once a write to it is not done within ten seconds, and a publisher may wait that long on it, once. Redis holds up to 32 MiB for such a subscriber and never waits. Once dropped, it is sent nothing more and counted no more; its connection is closed at its next command, when the client closes it, or within a minute.
- A message published while a subscriber runs a batch of commands may come between two of their answers, where Redis runs a client's pipeline with nothing between. Two messages published at once to a connection subscribed to a channel and to a pattern that matches it may come as both messages and then both pattern messages, where Redis sends each message's pair together. Larder runs every connection at once, on every core.
