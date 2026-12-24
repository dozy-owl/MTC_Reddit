CREATE TABLE communities (
  community_id UUID PRIMARY KEY,
  slug TEXT NOT NULL UNIQUE,
  title TEXT NOT NULL,
  description TEXT,
  rules TEXT,
  owner_id UUID NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE TABLE community_members (
  community_id UUID NOT NULL REFERENCES communities(community_id),
  user_id UUID NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('member','moderator','owner')),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY(community_id, user_id)
);
CREATE INDEX idx_members_user ON community_members(user_id);

CREATE TABLE community_idempotency (
  idempotency_key TEXT PRIMARY KEY,
  request_hash TEXT NOT NULL,
  community_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
