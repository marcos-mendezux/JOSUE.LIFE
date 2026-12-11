# JOSUE.LIFE

General-purpose video sharing platform and CMS.

## Setup

1. Copy `.env.example` to `.env`.
2. Configure PostgreSQL and DATABASE_URL.
3. Set a unique SESSION_SECRET (at least 32 characters).
4. Run `npm install`.
5. Run `npm run db:migrate`.
6. Run `npm run admin:create`.
7. Run `npm test`.
8. Run `npm start`.

Open http://127.0.0.1:3000

Uploads are private until approved by an administrator.
Use HTTPS, secure backups, upload scanning, and production-grade storage before public deployment.
