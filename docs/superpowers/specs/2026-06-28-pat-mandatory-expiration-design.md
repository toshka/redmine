# PAT Mandatory Expiration + Admin Max-Lifetime Cap — Design

- **Date:** 2026-06-28
- **Branch:** `feature/personal-api-tokens`
- **Upstream issue:** [#43881 — Strengthen API Authentication](https://www.redmine.org/issues/43881)
- **Builds on:** `2026-06-27-personal-access-tokens-design.md` (PAT core)
- **Status:** Approved design, ready for implementation planning

## 1. Background

PAT core shipped expiration as **optional** (`expires_on` nullable, null = never). The
issue #43881 actually calls for **mandatory expiration**, and community feedback asked for
admin control over token lifetime. This change makes expiration mandatory and adds an
admin-configurable maximum lifetime, reversing the earlier "optional, no cap" decision.

The feature is **unreleased on this branch**, so there are no production tokens to migrate.

## 2. Goals

- Every PAT **must** have an expiration date (no never-expiring tokens).
- Admins can cap how far in the future an expiry may be set (max lifetime in days).
- Default cap is **365 days**; `0` means no maximum.
- Clear validation + UI guard rails; server validation is authoritative.

## 3. Decisions (locked)

| # | Decision | Choice |
|---|----------|--------|
| 1 | Expiration | **Mandatory** (model-level presence validation) |
| 2 | Picker UX | A single **required date field** with `min`/`max` guard rails; no presets |
| 3 | Prefill | **None** — the user actively chooses a date |
| 4 | Admin cap | New setting `personal_access_token_max_lifetime_days`, **default 365**, `0` = no maximum |
| 5 | Lower bound | Expiry of **today is allowed** (reject only past dates) — unchanged from core |
| 6 | DB column | **Amend** the original `CreatePersonalAccessTokens` migration to `null: false` |
| 7 | Cap changes | **Not retroactive** — existing tokens keep their `expires_on`; the cap only constrains creation |

## 4. Setting

`config/settings.yml`:

```yaml
personal_access_token_max_lifetime_days:
  default: 365
```

- Helper on the model: `PersonalAccessToken.max_lifetime_days` → `Setting.personal_access_token_max_lifetime_days.to_i`.
- `0` (or negative, treated as 0) → no upper bound.
- Admin UI: a text field on the **API** settings tab (`app/views/settings/_api.html.erb`),
  rendered below the REST web service toggle via `setting_text_field
  :personal_access_token_max_lifetime_days, :size => 6`.
- Gating: the cap is only meaningful when REST API (and thus PATs) is enabled, but the
  field can always render on the API tab — it is inert when REST API is off, consistent
  with how other API settings display.

## 5. Model — `PersonalAccessToken`

### 5.1 Validation

```ruby
validates :expires_on, presence: true
validate :expiry_within_allowed_range, on: :create

def self.max_lifetime_days
  Setting.personal_access_token_max_lifetime_days.to_i
end

private

def expiry_within_allowed_range
  return if expires_on.blank? # presence validation handles the blank case

  today = User.current.today
  if expires_on < today
    errors.add(:expires_on, :invalid)
  else
    max = self.class.max_lifetime_days
    if max > 0 && expires_on > today + max
      errors.add(:expires_on, :pat_expiry_too_far, count: max)
    end
  end
end
```

- This replaces the core's `expiry_not_in_the_past`.
- `presence: true` is unconditional (applies on create; tokens are never edited).
- The range check runs `on: :create` (consistent with core).
- Equality is allowed at both ends: `today` is valid; exactly `today + max` is valid.

### 5.2 `generate!`

The `expires_on:` keyword becomes **required** (drop the `nil` default):

```ruby
def self.generate!(user, name:, expires_on:)
```

`expired?` is unchanged.

## 6. Database

Amend `db/migrate/20260627000001_create_personal_access_tokens.rb`:

```ruby
t.date :expires_on, null: false
```

Developers re-run `RAILS_ENV=test bin/rails db:migrate` and the development equivalent; the
test schema regenerates. No data migration is needed (no existing rows). `db/schema.rb` is
gitignored in this repo, so only the migration file changes in git.

## 7. UI — new-token form (`app/views/personal_access_tokens/new.html.erb`)

```erb
<p>
  <%= f.date_field :expires_on,
        :required => true,
        :min => User.current.today,
        :max => PersonalAccessToken.max_lifetime_days > 0 ?
                  User.current.today + PersonalAccessToken.max_lifetime_days : nil %>
  <% if PersonalAccessToken.max_lifetime_days > 0 %>
    <em class="info"><%= l(:label_personal_access_token_max_expiry,
                          :date => format_date(User.current.today + PersonalAccessToken.max_lifetime_days)) %></em>
  <% end %>
</p>
```

- `required` + `min`/`max` are client-side guard rails; the model validation is the source
  of truth (a crafted POST bypassing the widget is still rejected).
- The hint line shows the latest allowed date when a cap is set.

## 8. Controller

No structural change. `create` still passes the submitted value to `generate!`; a blank or
out-of-range date raises `ActiveRecord::RecordInvalid`, which the existing `rescue`
re-renders as `new` with `error_messages_for`. (The `.presence` call may be dropped since
blank now legitimately fails presence validation, but keeping it is harmless.)

## 9. Locale (`config/locales/en.yml`)

- `setting_personal_access_token_max_lifetime_days: Maximum personal access token lifetime (days)`
- `label_personal_access_token_max_expiry: "Maximum allowed: %{date}"`
- Error message for the cap, e.g. under `en.errors` / activerecord messages:
  `pat_expiry_too_far: "cannot be more than %{count} days in the future"`
  (wire it so `error_messages_for` renders "Expires on cannot be more than 365 days in the
  future"). The past-date case reuses the existing `:invalid` message.

## 10. Test impact (important)

Making `expires_on` mandatory breaks every existing helper call that creates a token
without an expiry. **All `PersonalAccessToken.generate!(user, name: ...)` calls across the
test suite must pass a valid `expires_on`** (e.g. `expires_on: User.current.today + 30`).
Affected files include `test/unit/personal_access_token_test.rb`,
`test/integration/api_test/personal_access_token_auth_test.rb`,
`test/functional/personal_access_tokens_controller_test.rb`,
`test/functional/users_controller_test.rb`, and `test/functional/my_controller_test.rb`.

### New / updated tests

**Unit (`test/unit/personal_access_token_test.rb`):**
- `expires_on` is required → blank is invalid (`errors[:expires_on]` present).
- Past date → invalid.
- `today` → valid (boundary).
- Within cap → valid; exactly `today + cap` → valid (boundary).
- Beyond cap → invalid, with the `pat_expiry_too_far` error.
- `max_lifetime_days == 0` → any future date allowed (no upper bound), with `with_settings`.
- `max_lifetime_days` helper returns the setting as an integer.

**Functional (`test/functional/personal_access_tokens_controller_test.rb`):**
- `create` with blank expiry → re-renders `new`, no record created, error shown.
- `create` beyond the cap → re-renders `new`, no record created.
- `create` within the cap → succeeds and reveals the token.

**Setting (`test/unit/setting_test.rb`):**
- `personal_access_token_max_lifetime_days` defaults to `365`.

## 11. Out of scope

- Minimum-lifetime enforcement (no floor requested).
- Retroactive invalidation when the admin lowers the cap.
- Per-role or per-user cap overrides (single global cap only).
- Changing the legacy API key (it remains non-expiring; this is PAT-only).

## 12. Affected files

- Edit: `db/migrate/20260627000001_create_personal_access_tokens.rb` (`null: false`)
- Edit: `config/settings.yml` (new setting)
- Edit: `app/models/personal_access_token.rb` (presence + range validation, `max_lifetime_days`, `generate!` signature)
- Edit: `app/views/personal_access_tokens/new.html.erb` (required field, min/max, hint)
- Edit: `app/views/settings/_api.html.erb` (cap field)
- Edit: `config/locales/en.yml` (setting label, hint, error message)
- Edit: test files listed in §10
