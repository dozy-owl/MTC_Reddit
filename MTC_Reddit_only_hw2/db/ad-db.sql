CREATE TABLE campaigns (
  campaign_id UUID PRIMARY KEY,
  advertiser_id UUID NOT NULL,
  budget NUMERIC(14,2) NOT NULL CHECK (budget >= 0),
  targeting JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL CHECK (status IN ('draft','active','paused')),
  is_promoted BOOLEAN NOT NULL DEFAULT FALSE,
  promoted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE campaign_idempotency (
  idempotency_key TEXT PRIMARY KEY,
  campaign_id UUID NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('create','promote')),
  request_hash TEXT NOT NULL,
  response_json JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_campaigns_status ON campaigns(status);

-- Idempotency-Key повторно используется только с тем же request_hash;
-- несовпадение hash возвращает HTTP 409.
-- PromoteCampaign: UPDATE campaigns SET is_promoted = TRUE, promoted_at = COALESCE(promoted_at, now())
-- WHERE campaign_id = :campaign_id AND advertiser_id = :advertiser_id;

