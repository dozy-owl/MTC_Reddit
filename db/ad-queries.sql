-- 16a SelectCampaigns
SELECT campaign_id, advertiser_id, budget, targeting
FROM campaigns
WHERE status = 'active' AND targeting @> :targeting
ORDER BY is_promoted DESC, created_at DESC
LIMIT :limit;

-- 16b CreateCampaign (transaction; store idempotency key with campaign)
WITH claimed AS (
  INSERT INTO campaign_idempotency(idempotency_key, campaign_id, action)
  VALUES (:key, :campaign_id, 'create')
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING campaign_id
)
INSERT INTO campaigns(campaign_id, advertiser_id, budget, targeting, status)
SELECT :campaign_id, :advertiser_id, :budget, :targeting, 'pending'
FROM claimed;

-- 16b PromoteCampaign (transaction; repeat sets the same final state)
WITH claimed AS (
  INSERT INTO campaign_idempotency(idempotency_key, request_hash, response_json, campaign_id, action)
  VALUES (:key, :request_hash, :response_json, :campaign_id, 'create')
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING campaign_id
), created AS (
  INSERT INTO campaigns(campaign_id, advertiser_id, budget, targeting, status)
  SELECT :campaign_id, :advertiser_id, :budget, :targeting, 'pending'
  FROM claimed
  RETURNING campaign_id
)
SELECT
  (SELECT count(*) FROM claimed) AS claimed_count,
  (SELECT count(*) FROM created) AS created_count;