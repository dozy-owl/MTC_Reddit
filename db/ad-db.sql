CREATE TABLE campaigns (
  campaign_id UUID PRIMARY KEY,
  advertiser_id UUID NOT NULL,
  budget NUMERIC(14,2) NOT NULL CHECK (budget >= 0),
  targeting JSONB NOT NULL DEFAULT '{}'::jsonb,
  status TEXT NOT NULL,
  is_promoted BOOLEAN NOT NULL DEFAULT FALSE,
  promoted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE campaign_idempotency (
  idempotency_key TEXT PRIMARY KEY,
  request_hash    TEXT NOT NULL,
  response_json   JSONB NOT NULL,
  campaign_id     UUID,
  action          TEXT NOT NULL DEFAULT 'create' CHECK (action IN ('create','promote')),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX idx_campaigns_status ON campaigns(status);

-- PromoteCampaign: UPDATE campaigns SET is_promoted = TRUE, promoted_at = now()
-- WHERE campaign_id = :campaign_id AND advertiser_id = :advertiser_id;

