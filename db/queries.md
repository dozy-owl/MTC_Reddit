# SQL operations mapped to C4 links

These operation names are the storage contracts referenced by `CONTRACTS` and `TRACE`.

## post-db — PostgreSQL

| C4 link | Query operation | SQL effect |
|---|---|---|
| 12a | SelectPost | `SELECT ... FROM posts WHERE post_id = :id AND deleted_at IS NULL` |
| 12b | SelectComments | `SELECT ... FROM comments WHERE post_id = :id AND deleted_at IS NULL ORDER BY created_at` |
| 12c | CreateComment | Insert idempotency record and comment in one transaction; increment `posts.comment_count` |
| 12d | UpsertVote | `INSERT ... ON CONFLICT (post_id,user_id) DO UPDATE`; recalculate score delta |
| 12e | SoftDeletePost | `UPDATE posts SET deleted_at=now() WHERE post_id=:id AND deleted_at IS NULL` |
| 12f | SelectFeedPosts | select post summaries for the requested post IDs |
| 12g | CheckIdempotency | lookup by unique `idempotency_key` and compare request hash |
| 12h | SoftDeleteComment | soft-delete comment and decrement comment count in one transaction |

## community-db — PostgreSQL

| C4 link | Query operation | SQL effect |
|---|---|---|
| 14a | ListSubscriptions | select communities for the user |
| 14b | CreateCommunity | insert community and owner membership in one transaction |
| 14c | UpdateCommunity | update title/rules after owner authorization |
| 14d | AddModerator | insert membership with role `moderator`; unique (community_id,user_id) |
| 14e | CheckModerator | select membership role for community/user |
| 14f | CheckOwner | select membership role and require `owner` |

## ad-db — PostgreSQL

| C4 link | Query operation | SQL effect |
|---|---|---|
| 16a | SelectCampaigns | select active campaigns matching targeting |
| 16b | CreateCampaign | insert campaign and idempotency mapping |
| 16b | PromoteCampaign | update `is_promoted` and `promoted_at` for campaign owner |

Transactions are retried only for transient serialization/deadlock errors and only when the operation has an idempotency mechanism or is naturally repeatable.
