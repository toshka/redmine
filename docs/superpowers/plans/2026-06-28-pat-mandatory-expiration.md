# PAT Mandatory Expiration + Admin Max-Lifetime Cap — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make every personal access token require an expiration date, bounded by an admin-configurable maximum lifetime (default 365 days).

**Architecture:** A new integer setting `personal_access_token_max_lifetime_days` gates how far in the future an expiry may be set. The `PersonalAccessToken` model gains a presence validation on `expires_on` plus a range check (not past, not beyond the cap); the column becomes `NOT NULL`. The new-token form makes the date field required with `min`/`max` guard rails. Server validation is authoritative.

**Tech Stack:** Ruby on Rails 7.2, minitest with `fixtures :all`, Redmine `Setting`.

## Global Constraints

- Ruby `>= 3.2.0, < 3.5.0`, Rails `7.2.3`. Branch: `feature/personal-api-tokens`.
- Builds on shipped PAT core. Spec: `docs/superpowers/specs/2026-06-28-pat-mandatory-expiration-design.md`.
- New setting: `personal_access_token_max_lifetime_days`, **default `365`**, `0` = no maximum.
- Expiry rules: `expires_on` is **required**; **today is allowed**; reject `< today`; reject `> today + cap` when cap > 0. Equality allowed at both ends.
- `expired?` is unchanged. The legacy API key is unchanged (still non-expiring).
- The PAT table is created by `db/migrate/20260627000001_create_personal_access_tokens.rb`; `db/schema.rb` is gitignored (only the migration file is tracked).
- All new user-facing strings go in `config/locales/en.yml` only. Custom validation messages go under the `activerecord.errors.messages` block (where Redmine keeps e.g. `greater_than_start_date`).
- Every Ruby file keeps `# frozen_string_literal: true` + the GPLv2 header.
- Tests are minitest: `bin/rails test <path>` / `<path>:<line>`. Run `bundle exec rubocop <changed .rb>` before each commit.

---

### Task 1: Admin max-lifetime setting

**Files:**
- Modify: `config/settings.yml` (after the `rest_api_enabled` block, ~line 333)
- Modify: `app/views/settings/_api.html.erb`
- Modify: `config/locales/en.yml`
- Modify: `app/models/personal_access_token.rb` (add `max_lifetime_days` class method)
- Test: `test/unit/setting_test.rb`, `test/unit/personal_access_token_test.rb`

**Interfaces:**
- Produces:
  - `Setting.personal_access_token_max_lifetime_days` (string; default `"365"`)
  - `PersonalAccessToken.max_lifetime_days -> Integer` (0 = no cap)

- [ ] **Step 1: Add the setting**

In `config/settings.yml`, directly after the `rest_api_enabled:` block:

```yaml
personal_access_token_max_lifetime_days:
  default: 365
```

- [ ] **Step 2: Write the failing setting test**

Add to `test/unit/setting_test.rb` (before the final `end`):

```ruby
  def test_personal_access_token_max_lifetime_days_defaults_to_365
    assert_equal '365', Setting.personal_access_token_max_lifetime_days
  end
```

- [ ] **Step 3: Run it (passes once setting exists)**

Run: `bin/rails test test/unit/setting_test.rb -n test_personal_access_token_max_lifetime_days_defaults_to_365`
Expected: PASS.

- [ ] **Step 4: Write the failing model-helper test**

Add to `test/unit/personal_access_token_test.rb` (before the final `end`):

```ruby
  def test_max_lifetime_days_returns_integer
    with_settings :personal_access_token_max_lifetime_days => '90' do
      assert_equal 90, PersonalAccessToken.max_lifetime_days
    end
  end

  def test_max_lifetime_days_zero_means_no_cap
    with_settings :personal_access_token_max_lifetime_days => '0' do
      assert_equal 0, PersonalAccessToken.max_lifetime_days
    end
  end
```

- [ ] **Step 5: Run to verify failure**

Run: `bin/rails test test/unit/personal_access_token_test.rb -n "/max_lifetime_days/"`
Expected: FAIL — `NoMethodError: undefined method 'max_lifetime_days'`.

- [ ] **Step 6: Add the helper**

In `app/models/personal_access_token.rb`, add a class method (near `self.hash_token`):

```ruby
  def self.max_lifetime_days
    Setting.personal_access_token_max_lifetime_days.to_i
  end
```

- [ ] **Step 7: Run to verify pass**

Run: `bin/rails test test/unit/personal_access_token_test.rb -n "/max_lifetime_days/"`
Expected: PASS.

- [ ] **Step 8: Add the admin field + locale**

In `app/views/settings/_api.html.erb`, add below the `rest_api_enabled` checkbox row:

```erb
<p><%= setting_text_field :personal_access_token_max_lifetime_days, :size => 6 %></p>
```

In `config/locales/en.yml`, in the `setting_*` neighbourhood (near `setting_rest_api_enabled`):

```yaml
  setting_personal_access_token_max_lifetime_days: Maximum personal access token lifetime (days)
```

- [ ] **Step 9: Verify the settings page renders**

Run: `bin/rails test test/functional/settings_controller_test.rb -n test_get_edit`
Expected: PASS.

- [ ] **Step 10: Lint and commit**

```bash
bundle exec rubocop app/models/personal_access_token.rb test/unit/setting_test.rb test/unit/personal_access_token_test.rb
git add config/settings.yml app/views/settings/_api.html.erb config/locales/en.yml app/models/personal_access_token.rb test/unit/setting_test.rb test/unit/personal_access_token_test.rb
git commit -m "Add personal_access_token_max_lifetime_days setting"
```

---

### Task 2: Mandatory expiration + cap validation (model, migration, existing tests)

This task changes behaviour atomically: the presence/range validation, the `NOT NULL`
column, the `generate!` signature, and **all existing token-creation calls in the test
suite** must land together so the suite stays green.

**Files:**
- Modify: `db/migrate/20260627000001_create_personal_access_tokens.rb`
- Modify: `app/models/personal_access_token.rb`
- Modify: `config/locales/en.yml`
- Test: `test/unit/personal_access_token_test.rb`
- Update (keep green): `test/integration/api_test/personal_access_token_auth_test.rb`,
  `test/functional/personal_access_tokens_controller_test.rb`,
  `test/functional/users_controller_test.rb`

**Interfaces:**
- Consumes: `PersonalAccessToken.max_lifetime_days` (Task 1)
- Produces:
  - `PersonalAccessToken.generate!(user, name:, expires_on:)` — `expires_on` now **required**
  - Validation: `expires_on` present; not past; not beyond cap

- [ ] **Step 1: Update existing `generate!` calls to pass an expiry**

Expiration becomes mandatory, so every `PersonalAccessToken.generate!` call that does **not
already** pass `expires_on:` must add `expires_on: User.current.today + 30`. Leave calls
that already pass `expires_on:` (e.g. `expires_on: Date.tomorrow`) untouched.

Exact call sites to edit (add `expires_on: User.current.today + 30` as a keyword arg):
- `test/unit/personal_access_token_test.rb`: lines 28, 35, 42, 49, 50, 62, 69, 80, 97, 103, 110, 118, 125
- `test/functional/personal_access_tokens_controller_test.rb`: lines 32, 33, 56, 65, 73, 93, 102, 111
- `test/integration/api_test/personal_access_token_auth_test.rb`: line 25
- `test/functional/users_controller_test.rb`: line 1232

Also update the two controller `create` POSTs (which currently omit expiry) so they still
exercise their intended path. In `test/functional/personal_access_tokens_controller_test.rb`:
- `test_create_generates_token_and_reveals_plaintext_once`: change the params to
  `{:personal_access_token => {:name => 'deploy', :expires_on => (User.current.today + 30).to_s}}`
- `test_create_with_invalid_name_rerenders`: change the params to
  `{:personal_access_token => {:name => 'dup', :expires_on => (User.current.today + 30).to_s}}`
  (so the failure isolates the duplicate-name error, not the missing expiry)

- [ ] **Step 2: Write the new failing validation tests**

Append to `test/unit/personal_access_token_test.rb`:

```ruby
  def test_expires_on_is_required
    pat = PersonalAccessToken.new(user: @user, name: 'noexp', token_hash: 'z' * 64)
    assert_not pat.valid?
    assert pat.errors[:expires_on].present?
  end

  def test_expires_on_today_is_allowed
    pat, = PersonalAccessToken.generate!(@user, name: 'today', expires_on: User.current.today)
    assert pat.persisted?
  end

  def test_expires_on_at_cap_boundary_is_valid
    with_settings :personal_access_token_max_lifetime_days => '365' do
      pat, = PersonalAccessToken.generate!(@user, name: 'cap', expires_on: User.current.today + 365)
      assert pat.persisted?
    end
  end

  def test_expires_on_beyond_cap_is_invalid
    with_settings :personal_access_token_max_lifetime_days => '365' do
      pat = PersonalAccessToken.new(user: @user, name: 'far', token_hash: 'a' * 64,
                                    expires_on: User.current.today + 366)
      assert_not pat.valid?
      assert pat.errors[:expires_on].present?
    end
  end

  def test_no_cap_allows_far_future
    with_settings :personal_access_token_max_lifetime_days => '0' do
      pat, = PersonalAccessToken.generate!(@user, name: 'forever', expires_on: User.current.today + 4000)
      assert pat.persisted?
    end
  end
```

- [ ] **Step 3: Run to verify the new tests fail**

Run: `bin/rails test test/unit/personal_access_token_test.rb -n "/expires_on_is_required|beyond_cap/"`
Expected: FAIL — `test_expires_on_is_required` saves/validates without error; `beyond_cap` is still considered valid (no cap check yet).

- [ ] **Step 4: Replace the validation in the model**

In `app/models/personal_access_token.rb`, replace the existing presence-less expiry rule.
Change the validation declaration:

```ruby
  validates :expires_on, presence: true
  validate :expiry_within_allowed_range, on: :create
```

Replace the private `expiry_not_in_the_past` method with:

```ruby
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

- [ ] **Step 5: Make `expires_on` a required keyword in `generate!`**

In the same file, change the signature (drop the `nil` default):

```ruby
  def self.generate!(user, name:, expires_on:)
```

- [ ] **Step 6: Add the cap error message**

In `config/locales/en.yml`, inside the `activerecord.errors.messages` block (next to
`greater_than_start_date`):

```yaml
        pat_expiry_too_far: "cannot be more than %{count} days in the future"
```

- [ ] **Step 7: Amend the migration to NOT NULL**

In `db/migrate/20260627000001_create_personal_access_tokens.rb`, change the column to:

```ruby
      t.date :expires_on, null: false
```

- [ ] **Step 8: Re-apply the migration in both DBs**

Because the migration already ran, re-run it (the table is empty, `create_table` is reversible):

```bash
RAILS_ENV=development bin/rails db:migrate:redo VERSION=20260627000001
RAILS_ENV=test bin/rails db:migrate:redo VERSION=20260627000001
```

Expected: migration rolls back and re-applies; `personal_access_tokens.expires_on` is now `NOT NULL`.

- [ ] **Step 9: Run the full PAT model + dependent suites**

Run:
```bash
bin/rails test \
  test/unit/personal_access_token_test.rb \
  test/integration/api_test/personal_access_token_auth_test.rb \
  test/functional/personal_access_tokens_controller_test.rb \
  test/functional/users_controller_test.rb \
  test/functional/my_controller_test.rb
```
Expected: PASS, 0 failures (new validation tests green; all updated calls green).

- [ ] **Step 10: Lint and commit**

```bash
bundle exec rubocop app/models/personal_access_token.rb db/migrate/20260627000001_create_personal_access_tokens.rb test/unit/personal_access_token_test.rb test/functional/personal_access_tokens_controller_test.rb test/integration/api_test/personal_access_token_auth_test.rb test/functional/users_controller_test.rb
git add app/models/personal_access_token.rb db/migrate/20260627000001_create_personal_access_tokens.rb config/locales/en.yml test/unit/personal_access_token_test.rb test/functional/personal_access_tokens_controller_test.rb test/integration/api_test/personal_access_token_auth_test.rb test/functional/users_controller_test.rb
git commit -m "Require PAT expiration within the admin max-lifetime cap"
```

---

### Task 3: New-token form guard rails + functional coverage

**Files:**
- Modify: `app/views/personal_access_tokens/new.html.erb`
- Modify: `config/locales/en.yml`
- Test: `test/functional/personal_access_tokens_controller_test.rb`

**Interfaces:**
- Consumes: `PersonalAccessToken.max_lifetime_days`, the presence/cap validation (Task 2)

- [ ] **Step 1: Write the failing functional tests**

Add to `test/functional/personal_access_tokens_controller_test.rb`:

```ruby
  def test_create_with_blank_expiry_rerenders
    assert_no_difference 'PersonalAccessToken.count' do
      post :create, :params => {:personal_access_token => {:name => 'noexp', :expires_on => ''}}
    end
    assert_response :success
    assert_select '#errorExplanation'
  end

  def test_create_beyond_cap_rerenders
    with_settings :personal_access_token_max_lifetime_days => '365' do
      assert_no_difference 'PersonalAccessToken.count' do
        post :create, :params => {:personal_access_token =>
          {:name => 'far', :expires_on => (User.current.today + 366).to_s}}
      end
      assert_response :success
      assert_select '#errorExplanation'
    end
  end

  def test_new_form_shows_max_expiry_hint
    with_settings :personal_access_token_max_lifetime_days => '365' do
      get :new
      assert_response :success
      assert_select 'em.info'
    end
  end
```

- [ ] **Step 2: Run to verify failure**

Run: `bin/rails test test/functional/personal_access_tokens_controller_test.rb -n "/blank_expiry|beyond_cap|max_expiry_hint/"`
Expected: `blank_expiry` and `beyond_cap` pass already (validation from Task 2); `max_expiry_hint` FAILS (no `em.info` in the form yet).

- [ ] **Step 3: Update the form**

In `app/views/personal_access_tokens/new.html.erb`, replace the expires_on field line
(`<p><%= f.date_field :expires_on %></p>`) with:

```erb
    <p>
      <%= f.date_field :expires_on,
            :required => true,
            :min => User.current.today,
            :max => (PersonalAccessToken.max_lifetime_days > 0 ? User.current.today + PersonalAccessToken.max_lifetime_days : nil) %>
      <% if PersonalAccessToken.max_lifetime_days > 0 %>
        <em class="info"><%= l(:label_personal_access_token_max_expiry, :date => format_date(User.current.today + PersonalAccessToken.max_lifetime_days)) %></em>
      <% end %>
    </p>
```

- [ ] **Step 4: Add the hint locale string**

In `config/locales/en.yml`, near the other `label_personal_access_token*` keys:

```yaml
  label_personal_access_token_max_expiry: "Maximum allowed: %{date}"
```

- [ ] **Step 5: Run the functional tests**

Run: `bin/rails test test/functional/personal_access_tokens_controller_test.rb`
Expected: PASS (all tests, including the three new ones).

- [ ] **Step 6: Lint and commit**

```bash
bundle exec rubocop test/functional/personal_access_tokens_controller_test.rb
git add app/views/personal_access_tokens/new.html.erb config/locales/en.yml test/functional/personal_access_tokens_controller_test.rb
git commit -m "Make PAT expiry field required with max-lifetime guard rails"
```

---

### Task 4: Regression and verification

**Files:** none (verification only)

- [ ] **Step 1: Run all PAT-related suites**

Run:
```bash
bin/rails test \
  test/unit/personal_access_token_test.rb \
  test/unit/setting_test.rb \
  test/integration/api_test/personal_access_token_auth_test.rb \
  test/functional/personal_access_tokens_controller_test.rb \
  test/functional/my_controller_test.rb \
  test/functional/users_controller_test.rb
```
Expected: PASS, 0 failures, 0 errors.

- [ ] **Step 2: Regression on touched areas**

Run: `bin/rails test test/integration/api_test/ test/functional/settings_controller_test.rb`
Expected: PASS.

- [ ] **Step 3: Lint the full change set**

Run: `bundle exec rubocop app/models/personal_access_token.rb app/views/personal_access_tokens/new.html.erb db/migrate/20260627000001_create_personal_access_tokens.rb`
Expected: no offenses.

- [ ] **Step 4: Manual smoke (documented)**

Enable REST API + set the cap to e.g. 30 in Administration → Settings → API. In My account →
Manage personal access tokens → New: confirm the date field is required, the picker is
capped, the "Maximum allowed" hint shows; submitting a blank or >30-day date re-renders with
an error; a valid date within 30 days creates the token.

---

## Self-review notes

- **Spec coverage:** setting + admin field + helper (§4 → T1); mandatory presence + range/cap validation + `today` allowed + `generate!` required kwarg (§3, §5 → T2); `NOT NULL` migration (§6 → T2); form required + min/max + hint (§7 → T3); error/locale (§9 → T2/T3); test ripple for all `generate!` call sites (§10 → T2); new unit/functional/setting tests (§10 → T1/T2/T3). Out-of-scope items (§11) intentionally absent.
- **Atomicity:** the mandatory-expiration change and the existing-test updates are one task (T2) so the suite never goes red between tasks.
- **Type consistency:** `max_lifetime_days` (Integer), `generate!(user, name:, expires_on:)`, `expiry_within_allowed_range`, error key `:pat_expiry_too_far`, locale keys `setting_personal_access_token_max_lifetime_days` / `label_personal_access_token_max_expiry` used consistently across tasks.
- **Migration redo:** T2 Step 8 re-applies the amended migration in both DBs (the table is empty, so `create_table` redo is safe).
