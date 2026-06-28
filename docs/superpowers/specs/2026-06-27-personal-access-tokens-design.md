# Personal Access Tokens (PAT) — Design

- **Date:** 2026-06-27
- **Branch:** `feature/personal-api-tokens`
- **Upstream issue:** [#43881 — Strengthen API Authentication](https://www.redmine.org/issues/43881)
- **Status:** Approved design, ready for implementation planning

## 1. Background & motivation

Redmine today gives each user a **single, static, never-expiring API key** stored in
**plaintext** in the `tokens` table (`action = 'api'`, `max_instances: 1`). It is created
lazily by `User#api_key`, looked up by `User.find_by_api_key` →
`Token.find_active_user('api', key)`, and authenticated in
`ApplicationController#find_current_user` via the `?key=` param, the `X-Redmine-API-Key`
header, or HTTP Basic (key as username). It can be shown/reset from "My account"
(behind sudo mode). There is no expiration, no naming, no per-token revocation, and no
last-used visibility.

Upstream issue #43881 ("Strengthen API Authentication") proposes six enhancements. This
spec covers **only sub-proposal #1, Personal Access Tokens (PAT) — core**, which the issue
author themselves recommends shipping first. All other sub-proposals are out of scope
(see §9).

## 2. Goals

- Let a user create **multiple named tokens**, each independently revocable.
- Store tokens **hashed** (SHA256); show the plaintext **once**, at creation.
- Support an **optional expiration** date per token (no admin cap).
- Track **last used** (throttled) so users can spot stale/leaked tokens.
- Provide **self-service** management in "My account".
- Provide **per-user admin oversight** with revoke.
- Keep the **legacy single API key fully working** alongside PATs (no migration).
- Gate PATs on the **same condition as the legacy API key** (`rest_api_enabled`) — no separate setting.

## 3. Decisions (locked)

| # | Decision | Choice |
|---|----------|--------|
| 1 | Scope | PAT core only |
| 2 | Data model | New dedicated `PersonalAccessToken` model + table |
| 3 | Expiration | Optional, **no admin cap** (`expires_on` nullable; null = never) |
| 4 | Who can create | Any non-anonymous user, whenever `rest_api_enabled` is on |
| 5 | Legacy api key | Coexist, both work, **no migration** |
| 6 | Token format | Prefixed (`rmpat_`) + same transports; hashed lookup routed by prefix |
| 7 | Last-used | Throttled timestamp (update only if older than 10 min) |
| 8 | Feature gating | Same condition as the legacy API key: `rest_api_enabled` only (no separate setting) |
| 9 | Admin view | **Per-user** list + revoke on the admin user-edit page; global cross-user list **deferred** |
| 10 | Management UI | Login + **sudo mode** required |

## 4. Data model

New table `personal_access_tokens`:

| Column | Type | Constraints | Notes |
|--------|------|-------------|-------|
| `id` | pk | | |
| `user_id` | integer | not null, FK → `users`, indexed | owner |
| `name` | string | not null, **unique index on `(user_id, name)`** | user-given label; unique per user |
| `token_hash` | string (64) | not null, **unique index** | `Digest::SHA256.hexdigest(raw)` |
| `token_suffix` | string (8) | | last 4 chars of raw token, for display |
| `expires_on` | date | nullable | null = never; expired when `expires_on < User-local today` |
| `last_used_on` | datetime | nullable | throttled (see §7) |
| `created_on` | datetime | not null | |
| `updated_on` | datetime | | |

Model: `PersonalAccessToken` (`app/models/personal_access_token.rb`).

- `belongs_to :user`
- `User has_many :personal_access_tokens, dependent: :destroy`
- Validations: `name` present and unique scoped to `user_id`; `token_hash` present + unique;
  `expires_on` (if present) not in the past at creation time.
- Constants: `PREFIX = 'rmpat_'`, raw entropy = `Redmine::Utils.random_hex(16)` (128-bit).

Key methods:

- `self.generate!(user, name:, expires_on: nil)` — builds raw token
  (`PREFIX + random_hex(16)`), stores `token_hash` + `token_suffix`, saves, and returns
  `[record, raw]`. Raw is never persisted.
- `self.authenticate(raw)` — returns the owning **active** user for a presented raw token,
  or `nil`. Steps: verify prefix, compute SHA256, `find_by(token_hash:)`, reject if
  `expired?` or user not active. (A direct indexed lookup on the full 256-bit digest is
  not vulnerable to timing/preimage attacks, so plain `find_by` is acceptable; no
  `secure_compare` needed.)
- `expired?` — `expires_on.present? && expires_on < user-local today`.
- `touch_last_used` — see §7.
- `masked` — `"#{PREFIX}…#{token_suffix}"` for display.

## 5. Authentication integration

In `ApplicationController#find_current_user`, both places that currently call
`User.find_by_api_key(key)` (the header/param branch and the HTTP-Basic-username branch)
route through one new private helper:

```ruby
def find_user_by_api_token(key)
  if key.to_s.start_with?(PersonalAccessToken::PREFIX)
    PersonalAccessToken.authenticate_and_touch(key)
  else
    User.find_by_api_key(key)   # legacy, unchanged
  end
end
```

- `authenticate_and_touch` wraps `authenticate` + `touch_last_used`.
- Gated by the existing `Setting.rest_api_enabled?` and `accept_api_auth?` checks that wrap
  this whole block — exactly like the legacy key. Doorkeeper/OAuth and
  `X-Redmine-Switch-User` are untouched.
- When `rest_api_enabled` is **off**, the whole API-auth block is skipped, so a
  `rmpat_`-prefixed key never authenticates (same as the legacy key → request is anonymous,
  protected endpoints return 403).

## 6. Configuration

**No new setting.** PATs are gated on the existing `Setting.rest_api_enabled?` — the *same
condition* as the legacy API key. When REST API is enabled, PAT management UI and PAT
authentication are available; when disabled, both are hidden/rejected. There is no separate
`personal_access_tokens_enabled` toggle.

## 7. Last-used tracking (throttled)

```ruby
def touch_last_used
  if last_used_on.nil? || last_used_on < 10.minutes.ago
    update_column(:last_used_on, Time.now)
  end
end
```

`update_column` skips validations/callbacks and avoids bumping `updated_on`, keeping the
per-request cost to at most one indexed write every 10 minutes per token.

## 8. User interface

### 8.1 Self-service — "My account"

New `PersonalAccessTokensController` with routes nested under the existing `/my/`
namespace. `before_action :require_login` and `require_sudo_mode` on all actions
(consistent with `MyController#reset_api_key`), plus a guard that 404s when
`rest_api_enabled` is off. Hidden entirely when REST API is disabled.

- **index** — table of the current user's tokens: name, masked value (`rmpat_…a1b2`),
  created, last used, expires (or "Never"), status (Active / Expired). Surfaced in the
  My-account page/sidebar **alongside** the retained legacy api-key block.
- **new / create** — form: `name` (required) + optional `expires_on` date. On success,
  render a one-time view showing the **full plaintext token** in a copy box with a clear
  "you will not be able to see this token again" warning.
- **destroy** — revoke (delete) one of the current user's tokens, with confirmation.

Ownership is always scoped to `User.current`; a user can never see or act on another
user's tokens through this controller.

### 8.2 Admin oversight — per user

On the admin user-edit page (`UsersController#edit`, `app/views/users/edit.html.erb` /
the user form partials), add a read-only list of the selected user's PATs (name, created,
last used, expires, status) with a **revoke** action per row. No creation from the admin
side. Reuses admin authorization already enforced by `UsersController`.

## 9. Out of scope (deferred)

Per the issue's incremental plan, the following are explicitly **not** in this effort:

- Scoped / granular per-token permissions (read-only, per-project, per-endpoint).
- Rate limiting / HTTP 429.
- Structured, queryable audit logging (beyond `last_used_on`) and anomaly notifications.
- Endpoint-level enable/disable controls.
- CORS configuration.
- **Global cross-user admin token list** (instance-wide table with filtering) — only the
  per-user admin view ships now.
- Auto-purge of expired tokens — expired tokens remain visible (marked "Expired") and are
  removed by the user/admin via revoke. (May be added to an existing token-cleanup task
  later.)
- Exposing PAT management via the REST API — management is UI-only for now. The existing
  `my/account.api.rsb` continues to expose the **legacy** `api_key` only.

## 10. Security considerations

- Tokens stored only as SHA256 digests; plaintext shown once and never logged. Ensure the
  raw token / `key` param is covered by Rails parameter filtering.
- High-entropy (128-bit) random tokens; SHA256 (fast hash) is appropriate because the
  input is not a low-entropy password.
- Management gated by sudo mode.
- `rest_api_enabled` gates PAT auth and UI, identical to the legacy API key.
- Prefix enables external secret-scanning tooling to detect leaked tokens.

## 11. Testing plan

**Unit — `test/unit/personal_access_token_test.rb`**
- `generate!` returns `[record, raw]`; raw has `rmpat_` prefix; `token_hash` equals
  SHA256 of raw; `token_suffix` equals last 4 chars; raw is not stored anywhere.
- `authenticate` returns owner for a valid raw token; `nil` for wrong/garbage/empty,
  for expired tokens, and for locked/inactive users.
- `expired?` true/false around `expires_on` boundary; null `expires_on` never expires.
- `touch_last_used` writes when nil or older than 10 min; **no-ops** within the window.
- Validations: name required + unique per user; expiry not in the past.
- `dependent: :destroy` removes tokens when the user is destroyed.

**Functional — `test/functional/personal_access_tokens_controller_test.rb`**
- index/new/create/destroy happy paths.
- create shows plaintext exactly once; index never shows plaintext (only masked).
- destroy revokes; subsequent auth with that token fails.
- A user cannot destroy another user's token (404/forbidden).
- All actions require login and sudo mode.
- Routes/UI 404/absent when `rest_api_enabled` is off.

**Integration — `test/integration/api_test/personal_access_token_auth_test.rb`**
- Authenticate via `X-Redmine-API-Key` header, `?key=` param, and HTTP Basic (token as
  username) for a representative protected endpoint.
- Expired token rejected (401).
- REST API disabled → PAT rejected (403), identical to the legacy key; legacy key works when REST API is enabled in the same run.
- Unknown / malformed `rmpat_` token rejected.
- `last_used_on` updated after a successful authenticated request.

**Admin — extend `test/functional/users_controller_test.rb`**
- Admin user-edit page lists the target user's PATs.
- Admin can revoke a user's token; revoked token no longer authenticates.

**Fixtures**
- `test/fixtures/personal_access_tokens.yml` (active token, expired token, token for a
  locked user) with precomputed `token_hash` values and known raw counterparts for
  integration auth.

**i18n**
- Add English locale strings for all new labels/buttons/flash messages
  (`config/locales/en.yml`); other locales left for upstream translators.

## 12. Affected / new files (anticipated)

- New: `app/models/personal_access_token.rb`
- New: `app/controllers/personal_access_tokens_controller.rb`
- New: `app/views/personal_access_tokens/` (index, new, create/show-once partials)
- New: `db/migrate/<ts>_create_personal_access_tokens.rb`
- New: `test/fixtures/personal_access_tokens.yml` + the three test files above
- Edit: `app/models/user.rb` (association)
- Edit: `app/controllers/application_controller.rb` (`find_user_by_api_token` + wiring)
- Edit: `config/routes.rb` (nested under `/my`)
- Edit: `config/settings.yml` (new setting)
- Edit: `config/locales/en.yml` (strings)
- Edit: My-account views/sidebar (link to PAT management)
- Edit: admin user-edit views (per-user PAT list + revoke)
- Edit: `db/schema.rb` (generated by migration)
