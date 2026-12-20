-- 14a ListSubscriptions
SELECT community_id
FROM community_members
WHERE user_id = :user_id AND role IN ('member','moderator','owner');

-- 14b CreateCommunity (transaction; create owner membership with community)
WITH claimed AS (
  INSERT INTO community_idempotency(idempotency_key, request_hash, community_id)
  VALUES (:key, :request_hash, :community_id)
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING community_id
), created AS (
  INSERT INTO communities(community_id, slug, title, description, owner_id)
  SELECT :community_id, :slug, :title, :description, :owner_id
  FROM claimed
  RETURNING community_id, owner_id
)
INSERT INTO community_members(community_id, user_id, role)
SELECT community_id, owner_id, 'owner' FROM created;

-- 14c UpdateCommunity
UPDATE communities SET title = :title, rules = :rules
WHERE community_id = :community_id AND owner_id = :owner_id;

-- 14d AddModerator (owner role is never downgraded; duplicate membership is read back)
INSERT INTO community_members(community_id, user_id, role)
VALUES (:community_id, :moderator_user_id, 'moderator')
ON CONFLICT (community_id, user_id) DO NOTHING;
-- После INSERT сервис читает текущую роль: повторное назначение moderator
-- возвращает существующую запись; конфликт с owner/несовместимым состоянием -> 409.
SELECT community_id, user_id, role
FROM community_members
WHERE community_id = :community_id AND user_id = :moderator_user_id;

-- 14e CheckModerator
SELECT EXISTS (
  SELECT 1 FROM community_members
  WHERE community_id = :community_id AND user_id = :user_id
    AND role IN ('moderator','owner')
);

-- 14f CheckOwner
SELECT EXISTS (
  SELECT 1 FROM community_members
  WHERE community_id = :community_id AND user_id = :user_id
    AND role = 'owner'
);

-- При конфликте Idempotency-Key сервис читает существующую запись и сравнивает hash:
-- SELECT request_hash, community_id FROM community_idempotency WHERE idempotency_key = :key;
-- тот же hash -> вернуть прежнее сообщество; другой hash -> HTTP 409.
