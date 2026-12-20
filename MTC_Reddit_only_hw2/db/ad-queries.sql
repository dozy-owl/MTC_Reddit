-- 16a SelectCampaigns
SELECT campaign_id, advertiser_id, budget, targeting
FROM campaigns
WHERE status = 'active' AND targeting @> :targeting
ORDER BY is_promoted DESC, created_at DESC
LIMIT :limit;

-- 16b CreateCampaign (transaction; store idempotency key with campaign)
WITH claimed AS (
  INSERT INTO campaign_idempotency(idempotency_key, campaign_id, action, request_hash, response_json)
  VALUES (:key, :campaign_id, 'create', :request_hash, jsonb_build_object('campaignId', :campaign_id))
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING campaign_id
)
INSERT INTO campaigns(campaign_id, advertiser_id, budget, targeting, status)
SELECT :campaign_id, :advertiser_id, :budget, :targeting, 'draft'
FROM claimed;

-- 16c PromoteCampaign (transaction; claim key before changing campaign state)
WITH claimed AS (
  INSERT INTO campaign_idempotency(idempotency_key, campaign_id, action, request_hash, response_json)
  VALUES (:key, :campaign_id, 'promote', :request_hash, jsonb_build_object('campaignId', :campaign_id, 'isPromoted', true))
  ON CONFLICT (idempotency_key) DO NOTHING
  RETURNING campaign_id
)
UPDATE campaigns
SET is_promoted = TRUE, promoted_at = COALESCE(promoted_at, now())
WHERE campaign_id = :campaign_id AND advertiser_id = :advertiser_id
  AND EXISTS (SELECT 1 FROM claimed);

-- При конфликте ключа сервис читает сохранённые request_hash/response_json:
-- тот же hash -> вернуть сохранённый результат без повторного UPDATE; другой hash -> HTTP 409.
SELECT request_hash, response_json
FROM campaign_idempotency
WHERE idempotency_key = :key;

-- Для CreateCampaign при конфликте Idempotency-Key выполняется тот же lookup:
-- SELECT request_hash, response_json FROM campaign_idempotency WHERE idempotency_key = :key;
-- hash должен совпадать; иначе сервис возвращает 409.
