# Redis key specification

Redis is a disposable cache; PostgreSQL is the source of truth.

| Key | Value | TTL | Commands | Used by |
|---|---|---:|---|---|
| `feed:{userId}:{pageToken}` | serialized feed page | 60 s | GET, SETEX, DEL | feed-service |
| `post:{postId}` | serialized post summary | 60 s | GET, SETEX, DEL | post-service |
| `ads:{userId}` | serialized ad selection | 60 s | GET, SETEX, DEL | ad-service |

- Cache miss: query the owning service/database and refill cache.
- Vote/comment/moderation writes invalidate affected post/feed keys.
- Redis eviction policy: `allkeys-lru`.
- No durable user data is stored only in Redis.
