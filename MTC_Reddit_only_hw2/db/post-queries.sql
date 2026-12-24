-- 12a SelectPost
SELECT post_id, community_id, author_id, title, body, score, comment_count
FROM posts
WHERE post_id = :post_id AND deleted_at IS NULL;

-- 12b SelectComments
SELECT comment_id, author_id, body, created_at
FROM comments
WHERE post_id = :post_id AND deleted_at IS NULL
ORDER BY created_at ASC
LIMIT :limit;

-- 12c CreateComment (inside one transaction; Idempotency-Key is unique)
WITH claimed AS (
  INSERT INTO idempotency_keys(idempotency_key, request_hash, response_json)
  VALUES (:key, :request_hash, jsonb_build_object('commentId', :comment_id))
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING idempotency_key
), inserted AS (
  INSERT INTO comments(comment_id, post_id, author_id, body)
  SELECT :comment_id, :post_id, :author_id, :body
  FROM claimed
  RETURNING post_id
)
UPDATE posts SET comment_count = comment_count + 1
WHERE post_id IN (SELECT post_id FROM inserted);

-- 12d UpsertVote; execute in one transaction.
-- First SELECT value FROM votes WHERE post_id=:post_id AND user_id=:user_id FOR UPDATE.
-- Then upsert and add (new value - old value) to posts.score.
INSERT INTO votes(post_id, user_id, value)
VALUES (:post_id, :user_id, :value)
ON CONFLICT (post_id, user_id)
DO UPDATE SET value = EXCLUDED.value, updated_at = now();
UPDATE posts SET score = score + :score_delta WHERE post_id = :post_id;

-- 12e SoftDeletePost
UPDATE posts SET deleted_at = now()
WHERE post_id = :post_id AND deleted_at IS NULL;

-- 12f SelectFeedPosts
SELECT post_id, title, score, created_at
FROM posts
WHERE post_id = ANY(:post_ids) AND deleted_at IS NULL;

-- 12g CheckIdempotency
SELECT request_hash, response_json
FROM idempotency_keys
WHERE idempotency_key = :key;

-- 12h SoftDeleteComment
WITH deleted AS (
  UPDATE comments SET deleted_at = now()
  WHERE comment_id = :comment_id AND deleted_at IS NULL
  RETURNING post_id
)
UPDATE posts SET comment_count = GREATEST(comment_count - 1, 0)
WHERE post_id IN (SELECT post_id FROM deleted);

-- 12i SelectModerationContext: resolve communityId before moderator authorization.
-- Exactly one of :post_id or :comment_id is supplied.
SELECT p.community_id, p.post_id
FROM posts p
WHERE p.post_id = :post_id AND p.deleted_at IS NULL
UNION ALL
SELECT p.community_id, p.post_id
FROM comments c
JOIN posts p ON p.post_id = c.post_id
WHERE c.comment_id = :comment_id AND c.deleted_at IS NULL AND p.deleted_at IS NULL
LIMIT 1;
