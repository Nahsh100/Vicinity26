# Deployment: Hetzner + Vercel

| Part | Host | Config in repo |
|---|---|---|
| PostgreSQL + PostGIS | Hetzner server, `postgis/postgis:17-3.5` container | `deploy/hetzner/docker-compose.yml` |
| API (NestJS) | Hetzner server, built from `apps/api/Dockerfile` | `deploy/hetzner/docker-compose.yml` |
| Web app (Expo web export) | Vercel project, root `apps/mobile` | `apps/mobile/vercel.json` |
| Admin portal (Next.js) | Vercel project, root `apps/admin` | `apps/admin/vercel.json` |
| Media | Cloudflare R2 | — |

Every value you must fill in is listed in the checklist at the end, and in [ENVIRONMENT.md](ENVIRONMENT.md).

## 1. The server (Hetzner)

The API and database run in `/opt/vicinity` on a Hetzner server (`5.222.7.137`, Helsinki) that is **shared with other apps**. Plutex's Caddy (`/opt/plutex/Caddyfile`) owns ports 80 and 443 and handles HTTPS for all of them; Vicinity's API joins its `plutex_edge` network as `vicinity-api:4000`. The database is private to Vicinity. No Vicinity container publishes a port.

| On the server, in `/opt/vicinity` | What it is |
|---|---|
| `api.env` | the API's variables (checklist below), root only, never in git |
| `db.env` | the database user, password and name, root only, never in git |
| `.env` | `RELEASE`, the image tag that is running |
| `releases/` | the source and build log of each release |
| `backups/` | nightly database dumps |

When editing the shared Caddyfile, append or edit it **in place** and run `caddy validate` before `caddy reload`. It is bind-mounted as a single file, so replacing it (as `sed -i` or `mv` do) leaves Caddy reading the old copy.

## 2. Releasing the API

```bash
bash deploy/hetzner/deploy.sh   # from the repo root; needs SSH access as root
```

It uploads the source in your working tree (committed or not, never env files), builds on the server at low priority, takes a database backup, and starts the new release. The container runs `prisma migrate deploy`, the idempotent seed, then the server. If it isn't healthy within 4 minutes, the previous release is started again; migrations stay applied.

- **Change a setting:** edit `/opt/vicinity/api.env`, then `cd /opt/vicinity && docker compose up -d api`.
- **Logs:** `cd /opt/vicinity && docker compose logs -f --tail 100 api`.
- **Backups:** `vicinity-backup.timer` runs `backup.sh` every night at 03:00 UTC. Nothing is pruned automatically, and dumps stay on the server unless `RCLONE_REMOTE` is set in `backup.env`. Use a private bucket for that: the media bucket is publicly readable.
- **Clean-up:** old images, `releases/` folders and dumps are kept until you remove them.

## 3. Media (Cloudflare R2)

1. Create a bucket (e.g. `vicinity-media`) and an **R2 API token** with *Object Read & Write* on that bucket. You'll get the account ID, access key ID and secret.
2. **Bucket → Settings → CORS policy.** Browsers upload straight to R2, so allow the web app origin:

```json
[{ "AllowedOrigins": ["https://<your-web-domain>"], "AllowedMethods": ["PUT", "GET"], "AllowedHeaders": ["*"], "MaxAgeSeconds": 3600 }]
```

3. Optional: connect a custom domain (or enable r2.dev) for public images, and set `R2_PUBLIC_BASE_URL`. Without it, every image is served through presigned URLs, which also works.

## 4. Web app (Vercel)

1. **Add New → Project →** this repo. Set **Root Directory** to `apps/mobile` and leave "Include files outside the root directory" on.
2. `apps/mobile/vercel.json` sets the install and build commands:
   - The build exports to `dist`.
   - It adds a single-page-app rewrite to `index.html` and long-term caching for hashed assets.
3. **Environment variable:** `EXPO_PUBLIC_API_URL=https://<api-domain>`, with no trailing slash and no `/api/v1`. This value is baked in at build time, so redeploy after changing it.
4. Deploy, and note the domain. It goes into the API's `CORS_ORIGINS` and `APP_PUBLIC_URL` and into the R2 CORS policy.

## 5. Admin portal (Vercel)

1. Create a second Vercel project from the same repo, with **Root Directory** `apps/admin`. The framework is detected as Next.js; `apps/admin/vercel.json` builds the shared package first.
2. **Environment variable:** `VICINITY_API_URL=https://<api-domain>`. It is only used server-side, and the browser never talks to the API directly.
3. Sign in with `SEED_ADMIN_EMAIL` / `SEED_ADMIN_PASSWORD`, then change the password.
4. Recommended: protect the deployment with Vercel's password or SSO protection, or put it on a private domain.

## Payments (Lenco mobile money)

Providers buy Pro/Business plans with MTN, Airtel or Zamtel mobile money. The integration is ported from the TUMA platform's Lenco adapter.

1. In the Lenco dashboard, create API keys and copy the **secret key** (`LENCO_SEC_KEY`) and the **webhook signing key** (`LENCO_WEBHOOK_SIGNATURE_KEY`).
2. Set the webhook URL to `https://<api-domain>/api/v1/webhooks/payments/lenco`.
3. Set `PAYMENT_PROVIDER=lenco` on the API and redeploy. To try it first, set `LENCO_API_URL=https://sandbox.lenco.co/access/v2` with sandbox keys.
4. Test it: from a provider account, open **Dashboard → Plan & billing**, buy one month of Pro, and approve the prompt on your phone.
   - The screen settles on its own (status polling).
   - The API log should show `Lenco webhook signature verified using …`.
   - The admin portal's **Plans & promotions** page lists the payment.
5. After the first live webhook, narrow `SIGNATURE_SCHEMES` in `apps/api/src/payments/lenco.gateway.ts` to the construction named in that log line.

Refunds and payouts are not automated. Refund in the Lenco dashboard, then adjust the provider's plan from their page in the admin portal.

## Google and Apple sign-in

Each provider stays hidden until its IDs are set.

**Google** (Google Cloud console → APIs & Services → Credentials → Create OAuth client ID):
1. **Web application:** add `https://vicinityzambia.com` and `http://localhost:8081` under *Authorised JavaScript origins*. Its client ID goes in `GOOGLE_CLIENT_IDS` (API) and `EXPO_PUBLIC_GOOGLE_WEB_CLIENT_ID` (web + EAS builds).
2. **Android:** package `zm.vicinity.app` plus the SHA-1 of your signing key (`eas credentials` shows it; add the Play App Signing SHA-1 too once you publish). No variable is needed; it just has to exist.
3. **iOS:** bundle ID `zm.vicinity.app`. Its client ID goes in `EXPO_PUBLIC_GOOGLE_IOS_CLIENT_ID` for EAS builds.
4. Configure the OAuth consent screen (app name, logo, privacy policy URL) and publish it.

**Apple** (Apple Developer → Certificates, IDs & Profiles):
1. Enable **Sign in with Apple** on the App ID `zm.vicinity.app`. EAS picks up the capability from `app.config.js` (`usesAppleSignIn`).
2. Keep `APPLE_CLIENT_IDS=zm.vicinity.app` on the API.
3. Apple sign-in is iPhone-only for now. Web and Android need a Services ID and a return URL, which is a later step.

Native Google sign-in needs a development or store build; it does not run in Expo Go, where the button is hidden.

## 6. Wire the URLs together

After the first deploys:

- On the API, set `CORS_ORIGINS=https://<web-domain>,https://<admin-domain>`, `APP_PUBLIC_URL=https://<web-domain>`, and `API_PUBLIC_URL=https://<api-domain>`. Then run `docker compose up -d api`.
- Smoke test:
  - `curl https://<api-domain>/api/v1/health` should return `database: ok` and a `postgis` version.
  - Open the web app: register, confirm your email via the SMTP message, create a provider, add a listing with a photo (tests R2), and book it from a second account.
  - Chat about the booking, accept it as the provider, and check notifications.

## Mobile apps (later)

Use EAS: `npx eas-cli@latest init`, then `eas build --platform android|ios` and `eas submit`. Set `EXPO_PUBLIC_API_URL` per build profile in `eas.json`. For push notifications, upload the FCM v1 key (Android) and let EAS manage the APNs key (iOS). For Android maps, create a Google Maps SDK for Android key (restricted to `zm.vicinity.app` and your signing SHA-1) and set it as the EAS secret `GOOGLE_MAPS_ANDROID_API_KEY`; iOS uses Apple Maps.

## CI

`.github/workflows/ci.yml` runs typecheck, all tests against a PostGIS service container, and production builds.

---

## Env checklist: values you must provide

### Hetzner: API (`/opt/vicinity/api.env`)

| Variable | Value |
|---|---|
| `NODE_ENV` | `production` |
| `DATABASE_URL` | `postgresql://vicinity:<password from db.env>@db:5432/vicinity` |
| `JWT_ACCESS_SECRET` | 48+ random chars: `node -e "console.log(require('crypto').randomBytes(48).toString('base64url'))"` |
| `STORAGE_SIGNING_SECRET` | another random value (same command) |
| `API_PUBLIC_URL` | `https://<api-domain>` |
| `APP_PUBLIC_URL` | `https://<web-domain>` |
| `CORS_ORIGINS` | `https://<web-domain>,https://<admin-domain>` |
| `STORAGE_DRIVER` | `r2` (the local driver is refused in production) |
| `R2_ACCOUNT_ID` / `R2_ACCESS_KEY_ID` / `R2_SECRET_ACCESS_KEY` / `R2_BUCKET` | from Cloudflare |
| `R2_PUBLIC_BASE_URL` | optional |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER` / `SMTP_PASSWORD` | **required in production** (the API refuses to start without `SMTP_HOST`). Any SMTP provider: Resend, Postmark, Brevo, SES, Mailgun |
| `MAIL_FROM` | e.g. `Vicinity <no-reply@your-domain>`, a sender your provider has verified |
| `SEED_ADMIN_EMAIL` / `SEED_ADMIN_PASSWORD` | your first super admin (strong password) |
| `SEED_DEMO_DATA` | leave unset; ignored in production |
| `EXPO_ACCESS_TOKEN` | optional |
| `PHONE_OTP_AUTH` | `true` to offer phone sign-in (SMS codes) |
| `OTP_PEPPER` | 32+ random chars (same command as the JWT secret) |
| `SMS_DRIVER` | `zamtel` |
| `ZAMTEL_SMS_API_KEY` | from Zamtel Bulk SMS |
| `SMS_SENDER_ID` | your sender id **registered with Zamtel** (e.g. `Vicinity`) |
| `GOOGLE_CLIENT_IDS` | Google **Web** OAuth client ID (enables Google sign-in) |
| `APPLE_CLIENT_IDS` | `zm.vicinity.app` (enables Sign in with Apple on iPhone) |
| `PAYMENT_PROVIDER` | `lenco` (or leave unset to launch without online payments) |
| `LENCO_SEC_KEY` | Lenco dashboard → API keys (secret key) |
| `LENCO_WEBHOOK_SIGNATURE_KEY` | Lenco dashboard → webhook signing key (required in production) |
| `LENCO_API_URL` | leave default for live; `https://sandbox.lenco.co/access/v2` to test with Lenco's sandbox |

### Vercel: web app (`apps/mobile`)

| Variable | Value |
|---|---|
| `EXPO_PUBLIC_API_URL` | `https://<api-domain>` |
| `EXPO_PUBLIC_WEB_URL` | `https://vicinityzambia.com` |
| `EXPO_PUBLIC_GOOGLE_WEB_CLIENT_ID` | Google Web OAuth client ID (shows the Google button) |
| `EXPO_PUBLIC_MAP_STYLE_URL` | optional: leave empty for the free OpenFreeMap street map, or a MapTiler/Stadia style URL with your key |

### Vercel: admin (`apps/admin`)

| Variable | Value |
|---|---|
| `VICINITY_API_URL` | `https://<api-domain>` |

Payments are optional: with `PAYMENT_PROVIDER` unset the app works and plan purchase is simply unavailable.
