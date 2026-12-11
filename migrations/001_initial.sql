CREATE TABLE IF NOT EXISTS users (
 id BIGSERIAL PRIMARY KEY,
 username VARCHAR(24) UNIQUE NOT NULL,
 email VARCHAR(254) UNIQUE NOT NULL,
 password_hash TEXT NOT NULL,
 role VARCHAR(20) NOT NULL DEFAULT 'creator'
 CHECK(role IN ('admin','creator')),
 status VARCHAR(20) NOT NULL DEFAULT 'active'
 CHECK(status IN ('active','suspended')),
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sessions (
 sid VARCHAR PRIMARY KEY,
 sess JSON NOT NULL,
 expire TIMESTAMP(6) NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_expire_idx ON sessions(expire);

CREATE TABLE IF NOT EXISTS videos (
 id BIGSERIAL PRIMARY KEY,
 user_id BIGINT NOT NULL REFERENCES users(id),
 title VARCHAR(100) NOT NULL,
 description VARCHAR(2000) NOT NULL DEFAULT '',
 filename VARCHAR(255) NOT NULL,
 mime_type VARCHAR(100) NOT NULL,
 file_size BIGINT NOT NULL,
 status VARCHAR(20) NOT NULL DEFAULT 'pending'
 CHECK(status IN ('pending','approved','rejected')),
 views BIGINT NOT NULL DEFAULT 0,
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS videos_status_date_idx
 ON videos(status,created_at DESC);
