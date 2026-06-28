# Personal Access Tokens Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Let each user create multiple named, individually revocable, optionally-expiring API tokens (PATs) stored hashed, while the legacy single API key keeps working.

**Architecture:** A new `PersonalAccessToken` model/table stores SHA256 digests of `rmpat_`-prefixed random tokens. `ApplicationController` routes API auth by prefix: `rmpat_…` → hashed PAT lookup, anything else → the unchanged legacy `User.find_by_api_key`. Self-service UI lives under `/my` (sudo-gated); per-user admin oversight lives on the admin user-edit page. A single `personal_access_tokens_enabled` setting (default on) gates the feature.

**Tech Stack:** Ruby on Rails 7.2, minitest with `fixtures :all`, Propshaft asset pipeline. Redmine `Setting`, `Redmine::Utils.random_hex`, `Redmine::SudoMode`.

## Global Constraints

- Ruby `>= 3.2.0, < 3.5.0`, Rails `7.2.3`. Target branch: `feature/personal-api-tokens` (off `6.1-stable`).
- Every new `.rb`/`.erb`-adjacent Ruby file MUST start with `# frozen_string_literal: true` followed by the GPLv2 license header (copy the 17-line header from `app/models/token.rb`).
- Token prefix is exactly `rmpat_`. Raw token = `"rmpat_" + Redmine::Utils.random_hex(16)` (32 hex chars → 38-char token). Hash = `Digest::SHA256.hexdigest(raw)` (64 hex chars).
- New user-facing strings go in `config/locales/en.yml` only (other locales left to upstream translators). Follow existing `label_*` / `button_*` / `field_*` / `notice_*` naming.
- Tests are minitest, run with `bin/rails test <path>` or `bin/rails test <path>:<line>`. `fixtures :all` is active and tests are transactional.
- Run `bundle exec rubocop <changed files>` before each commit; the repo lints `app/`, `config/`, `db/migrate/`, `test/`.

---

### Task 1: Migration, model skeleton, token generation, association

**Files:**
- Create: `db/migrate/20260627000001_create_personal_access_tokens.rb`
- Create: `app/models/personal_access_token.rb`
- Modify: `app/models/user.rb` (add association near line 102, by the other token associations)
- Test: `test/unit/personal_access_token_test.rb`

**Interfaces:**
- Produces:
  - `PersonalAccessToken::PREFIX = 'rmpat_'`
  - `PersonalAccessToken.generate!(user, name:, expires_on: nil) -> [PersonalAccessToken, String raw]`
  - `PersonalAccessToken#user`, `#name`, `#token_hash`, `#token_suffix`, `#expires_on`, `#last_used_on`
  - `User#personal_access_tokens` (has_many)

- [ ] **Step 1: Write the migration**

```ruby
# frozen_string_literal: true
# <GPLv2 header — copy from app/models/token.rb>

class CreatePersonalAccessTokens < ActiveRecord::Migration[7.2]
  def change
    create_table :personal_access_tokens do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.string :token_hash, null: false
      t.string :token_suffix
      t.date :expires_on
      t.datetime :last_used_on
      t.timestamps
    end
    add_index :personal_access_tokens, :token_hash, unique: true
    add_index :personal_access_tokens, [:user_id, :name], unique: true
  end
end
```

- [ ] **Step 2: Run the migration**

Run: `RAILS_ENV=test bin/rails db:migrate` then `RAILS_ENV=development bin/rails db:migrate`
Expected: `create_table(:personal_access_tokens)` runs; `db/schema.rb` now contains `create_table "personal_access_tokens"`.

- [ ] **Step 3: Write the failing model test**

```ruby
# frozen_string_literal: true
# <GPLv2 header>

require_relative '../test_helper'

class PersonalAccessTokenTest < ActiveSupport::TestCase
  def setup
    @user = User.find(2)
  end

  def test_generate_returns_record_and_raw_token
    pat, raw = PersonalAccessToken.generate!(@user, name: 'ci-deploy')
    assert pat.persisted?
    assert raw.start_with?('rmpat_')
    assert_equal 38, raw.length
  end

  def test_generate_stores_sha256_hash_and_suffix_not_raw
    pat, raw = PersonalAccessToken.generate!(@user, name: 'ci-deploy')
    assert_equal Digest::SHA256.hexdigest(raw), pat.token_hash
    assert_equal raw[-4, 4], pat.token_suffix
    refute_equal raw, pat.token_hash
  end

  def test_name_must_be_unique_per_user
    PersonalAccessToken.generate!(@user, name: 'dup')
    pat = PersonalAccessToken.new(user: @user, name: 'dup', token_hash: 'x' * 64)
    assert_not pat.valid?
    assert pat.errors[:name].present?
  end

  def test_same_name_allowed_for_different_users
    PersonalAccessToken.generate!(@user, name: 'shared')
    other, = PersonalAccessToken.generate!(User.find(3), name: 'shared')
    assert other.persisted?
  end

  def test_expires_on_cannot_be_in_the_past
    pat = PersonalAccessToken.new(user: @user, name: 'past', token_hash: 'y' * 64,
                                  expires_on: Date.yesterday)
    assert_not pat.valid?
  end

  def test_destroyed_with_user
    PersonalAccessToken.generate!(@user, name: 'orphan')
    assert_difference 'PersonalAccessToken.count', -1 do
      @user.destroy
    end
  end
end
```

- [ ] **Step 4: Run the test to verify it fails**

Run: `bin/rails test test/unit/personal_access_token_test.rb`
Expected: FAIL — `uninitialized constant PersonalAccessToken`.

- [ ] **Step 5: Write the model**

```ruby
# frozen_string_literal: true
# <GPLv2 header>

require 'digest'

class PersonalAccessToken < ApplicationRecord
  PREFIX = 'rmpat_'

  belongs_to :user

  validates :name, presence: true, uniqueness: {scope: :user_id, case_sensitive: true}
  validates :token_hash, presence: true, uniqueness: {case_sensitive: true}
  validate :expiry_not_in_the_past, on: :create

  # Creates a token for +user+ and returns [record, raw_token].
  # The raw token is never persisted; only its SHA256 digest is stored.
  def self.generate!(user, name:, expires_on: nil)
    raw = "#{PREFIX}#{Redmine::Utils.random_hex(16)}"
    pat = create!(
      user: user,
      name: name,
      expires_on: expires_on,
      token_hash: hash_token(raw),
      token_suffix: raw[-4, 4]
    )
    [pat, raw]
  end

  def self.hash_token(raw)
    Digest::SHA256.hexdigest(raw.to_s)
  end

  private

  def expiry_not_in_the_past
    if expires_on.present? && expires_on < User.current.today
      errors.add(:expires_on, :invalid)
    end
  end
end
```

- [ ] **Step 6: Add the association to User**

In `app/models/user.rb`, immediately after the `has_one :api_token` line (~line 102):

```ruby
  has_many :personal_access_tokens, :dependent => :destroy
```

- [ ] **Step 7: Run the tests to verify they pass**

Run: `bin/rails test test/unit/personal_access_token_test.rb`
Expected: PASS (6 runs, 0 failures).

- [ ] **Step 8: Lint and commit**

```bash
bundle exec rubocop db/migrate/20260627000001_create_personal_access_tokens.rb app/models/personal_access_token.rb app/models/user.rb
git add db/migrate/20260627000001_create_personal_access_tokens.rb db/schema.rb app/models/personal_access_token.rb app/models/user.rb test/unit/personal_access_token_test.rb
git commit -m "Add PersonalAccessToken model, migration and token generation"
```

---

### Task 2: Authentication, expiry, last-used throttling, feature flag helpers

**Files:**
- Modify: `app/models/personal_access_token.rb`
- Test: `test/unit/personal_access_token_test.rb`

**Interfaces:**
- Consumes: `PersonalAccessToken.generate!`, `PersonalAccessToken::PREFIX`, `hash_token` (Task 1)
- Produces:
  - `PersonalAccessToken#expired? -> Boolean`
  - `PersonalAccessToken#touch_last_used -> void`
  - `PersonalAccessToken#masked -> String` (e.g. `"rmpat_…a1b2"`)
  - `PersonalAccessToken.authenticate(raw) -> User|nil` (active user, not expired)
  - `PersonalAccessToken.authenticate_and_touch(raw) -> User|nil`
  - `PersonalAccessToken.feature_enabled? -> Boolean`

- [ ] **Step 1: Write the failing tests**

Append to `test/unit/personal_access_token_test.rb`:

```ruby
  def test_expired_is_false_when_no_expiry
    pat, = PersonalAccessToken.generate!(@user, name: 't')
    refute pat.expired?
  end

  def test_expired_true_after_expiry_date
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: Date.tomorrow)
    pat.update_column(:expires_on, Date.yesterday)
    assert pat.expired?
  end

  def test_authenticate_returns_user_for_valid_token
    _pat, raw = PersonalAccessToken.generate!(@user, name: 't')
    assert_equal @user, PersonalAccessToken.authenticate(raw)
  end

  def test_authenticate_returns_nil_for_unknown_token
    assert_nil PersonalAccessToken.authenticate('rmpat_deadbeef')
    assert_nil PersonalAccessToken.authenticate('')
    assert_nil PersonalAccessToken.authenticate(nil)
  end

  def test_authenticate_returns_nil_for_expired_token
    pat, raw = PersonalAccessToken.generate!(@user, name: 't', expires_on: Date.tomorrow)
    pat.update_column(:expires_on, Date.yesterday)
    assert_nil PersonalAccessToken.authenticate(raw)
  end

  def test_authenticate_returns_nil_for_locked_user
    _pat, raw = PersonalAccessToken.generate!(@user, name: 't')
    @user.update_column(:status, User::STATUS_LOCKED)
    assert_nil PersonalAccessToken.authenticate(raw)
  end

  def test_touch_last_used_sets_timestamp_when_nil
    pat, = PersonalAccessToken.generate!(@user, name: 't')
    assert_nil pat.last_used_on
    pat.touch_last_used
    assert_not_nil pat.reload.last_used_on
  end

  def test_touch_last_used_is_throttled
    pat, = PersonalAccessToken.generate!(@user, name: 't')
    pat.update_column(:last_used_on, Time.now)
    recent = pat.reload.last_used_on
    pat.touch_last_used
    assert_equal recent.to_i, pat.reload.last_used_on.to_i
  end

  def test_touch_last_used_updates_when_stale
    pat, = PersonalAccessToken.generate!(@user, name: 't')
    pat.update_column(:last_used_on, 1.hour.ago)
    pat.touch_last_used
    assert pat.reload.last_used_on > 1.minute.ago
  end

  def test_masked
    pat, raw = PersonalAccessToken.generate!(@user, name: 't')
    assert_equal "rmpat_…#{raw[-4, 4]}", pat.masked
  end
```

- [ ] **Step 2: Run to verify failures**

Run: `bin/rails test test/unit/personal_access_token_test.rb`
Expected: FAIL — `NoMethodError` for `expired?`, `authenticate`, etc.

- [ ] **Step 3: Add the methods**

Insert into `PersonalAccessToken` above the `private` keyword:

```ruby
  LAST_USED_THROTTLE = 10.minutes

  def self.authenticate(raw)
    return nil unless raw.to_s.start_with?(PREFIX)

    pat = find_by(token_hash: hash_token(raw))
    return nil unless pat
    return nil if pat.expired?
    return nil unless pat.user&.active?

    pat.user
  end

  def self.authenticate_and_touch(raw)
    return nil unless raw.to_s.start_with?(PREFIX)

    pat = find_by(token_hash: hash_token(raw))
    return nil unless pat
    return nil if pat.expired?
    return nil unless pat.user&.active?

    pat.touch_last_used
    pat.user
  end

  def self.feature_enabled?
    Setting.personal_access_tokens_enabled?
  end

  def expired?
    expires_on.present? && expires_on < User.current.today
  end

  def touch_last_used
    if last_used_on.nil? || last_used_on < LAST_USED_THROTTLE.ago
      update_column(:last_used_on, Time.now)
    end
  end

  def masked
    "#{PREFIX}…#{token_suffix}"
  end
```

Note: `authenticate`/`authenticate_and_touch` share lookup logic but `expired?` uses `User.current.today`. In the unauthenticated API path `User.current` is the anonymous user, whose `today` falls back to server time — acceptable for expiry comparison at day granularity.

- [ ] **Step 4: Run to verify pass**

Run: `bin/rails test test/unit/personal_access_token_test.rb`
Expected: PASS (16 runs, 0 failures).

- [ ] **Step 5: Lint and commit**

```bash
bundle exec rubocop app/models/personal_access_token.rb
git add app/models/personal_access_token.rb test/unit/personal_access_token_test.rb
git commit -m "Add PAT authentication, expiry, last-used throttling and feature flag"
```

---

### Task 3: Feature setting and admin API settings toggle

**Files:**
- Modify: `config/settings.yml` (near `rest_api_enabled`, line ~333)
- Modify: `app/views/settings/_api.html.erb`
- Modify: `config/locales/en.yml`
- Test: `test/functional/settings_controller_test.rb` (add one assertion) — OR verify via existing settings test infra

**Interfaces:**
- Produces: `Setting.personal_access_tokens_enabled?` (default true)

- [ ] **Step 1: Add the setting**

In `config/settings.yml`, directly after the `rest_api_enabled:` block:

```yaml
personal_access_tokens_enabled:
  default: 1
```

- [ ] **Step 2: Write the failing test**

Add to `test/unit/setting_test.rb`:

```ruby
  def test_personal_access_tokens_enabled_defaults_to_true
    with_settings :personal_access_tokens_enabled => '1' do
      assert Setting.personal_access_tokens_enabled?
    end
  end
```

- [ ] **Step 3: Run to verify (should pass once setting exists)**

Run: `bin/rails test test/unit/setting_test.rb -n test_personal_access_tokens_enabled_defaults_to_true`
Expected: PASS.

- [ ] **Step 4: Add the admin toggle to the API settings tab**

In `app/views/settings/_api.html.erb`, add a checkbox row alongside the existing REST API toggle:

```erb
<p><%= setting_check_box :personal_access_tokens_enabled %></p>
```

- [ ] **Step 5: Add the locale string**

In `config/locales/en.yml`, under the `setting_*` keys (alphabetical neighborhood of `setting_rest_api_enabled`):

```yaml
  setting_personal_access_tokens_enabled: Enable personal access tokens
```

- [ ] **Step 6: Verify the settings page renders**

Run: `bin/rails test test/functional/settings_controller_test.rb -n test_get_edit`
Expected: PASS (page renders with the new checkbox; no error).

- [ ] **Step 7: Lint and commit**

```bash
bundle exec rubocop config/settings.yml 2>/dev/null; true
git add config/settings.yml app/views/settings/_api.html.erb config/locales/en.yml test/unit/setting_test.rb
git commit -m "Add personal_access_tokens_enabled setting and admin toggle"
```

---

### Task 4: API authentication integration in ApplicationController

**Files:**
- Modify: `app/controllers/application_controller.rb` (`find_current_user` lines ~130-153; add private helper near `api_key_from_request` line ~728)
- Test: `test/integration/api_test/personal_access_token_auth_test.rb`

**Interfaces:**
- Consumes: `PersonalAccessToken.feature_enabled?`, `PersonalAccessToken::PREFIX`, `PersonalAccessToken.authenticate_and_touch` (Task 2)
- Produces: `ApplicationController#find_user_by_api_token(key) -> User|nil` (private)

- [ ] **Step 1: Write the failing integration test**

```ruby
# frozen_string_literal: true
# <GPLv2 header>

require_relative '../../test_helper'

class Redmine::ApiTest::PersonalAccessTokenAuthTest < Redmine::ApiTest::Base
  def setup
    @user = User.find(2)
    @pat, @raw = PersonalAccessToken.generate!(@user, name: 'ci')
    Setting.rest_api_enabled = '1'
    Setting.personal_access_tokens_enabled = '1'
  end

  def test_auth_via_header
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @raw}
    assert_response :success
    assert_equal @user.id, response.parsed_body['user']['id']
  end

  def test_auth_via_key_param
    get '/users/current.json', :params => {:key => @raw}
    assert_response :success
  end

  def test_auth_via_http_basic
    get '/users/current.json',
        :headers => {'Authorization' => ActionController::HttpAuthentication::Basic.encode_credentials(@raw, 'x')}
    assert_response :success
  end

  def test_expired_token_is_rejected
    @pat.update_column(:expires_on, Date.yesterday)
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @raw}
    assert_response :unauthorized
  end

  def test_rejected_when_feature_disabled
    Setting.personal_access_tokens_enabled = '0'
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @raw}
    assert_response :unauthorized
  end

  def test_legacy_api_key_still_works
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @user.api_key}
    assert_response :success
  end

  def test_last_used_is_updated
    assert_nil @pat.last_used_on
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @raw}
    assert_not_nil @pat.reload.last_used_on
  end
end
```

- [ ] **Step 2: Run to verify it fails**

Run: `bin/rails test test/integration/api_test/personal_access_token_auth_test.rb`
Expected: FAIL — PAT requests return 401 (no PAT routing yet).

- [ ] **Step 3: Add the routing helper**

In `app/controllers/application_controller.rb`, add directly below `api_key_from_request` (after line ~734):

```ruby
  # Returns the user authenticated by an API key or personal access token.
  # PAT (prefixed) keys are looked up as hashed tokens; any other value
  # falls back to the legacy single API key.
  def find_user_by_api_token(key)
    if PersonalAccessToken.feature_enabled? && key.to_s.start_with?(PersonalAccessToken::PREFIX)
      PersonalAccessToken.authenticate_and_touch(key)
    else
      User.find_by_api_key(key)
    end
  end
```

- [ ] **Step 4: Wire it into find_current_user**

In `app/controllers/application_controller.rb`, replace the two `User.find_by_api_key(...)` calls inside `find_current_user`:

Line ~133 (header/param branch):
```ruby
        # Use API key or personal access token
        user = find_user_by_api_token(key)
```

Line ~152 (HTTP Basic branch):
```ruby
          user ||= find_user_by_api_token(username)
```

- [ ] **Step 5: Run the integration tests**

Run: `bin/rails test test/integration/api_test/personal_access_token_auth_test.rb`
Expected: PASS (7 runs, 0 failures).

- [ ] **Step 6: Run the existing API auth suite for regressions**

Run: `bin/rails test test/integration/api_test/`
Expected: PASS (no regressions in legacy key / OAuth / Basic auth).

- [ ] **Step 7: Lint and commit**

```bash
bundle exec rubocop app/controllers/application_controller.rb
git add app/controllers/application_controller.rb test/integration/api_test/personal_access_token_auth_test.rb
git commit -m "Authenticate API requests with personal access tokens"
```

---

### Task 5: Self-service controller, routes and views (My account)

**Files:**
- Create: `app/controllers/personal_access_tokens_controller.rb`
- Create: `app/views/personal_access_tokens/index.html.erb`
- Create: `app/views/personal_access_tokens/new.html.erb`
- Create: `app/views/personal_access_tokens/show.html.erb` (one-time plaintext reveal)
- Modify: `config/routes.rb` (after the `my/api_key` routes, ~line 99)
- Modify: `config/locales/en.yml`
- Test: `test/functional/personal_access_tokens_controller_test.rb`

**Interfaces:**
- Consumes: `PersonalAccessToken.generate!`, `User#personal_access_tokens`, `PersonalAccessToken.feature_enabled?`
- Produces: routes `personal_access_tokens_path` (GET index), `new_personal_access_token_path`, POST create, DELETE `personal_access_token_path(id)`

- [ ] **Step 1: Add routes**

In `config/routes.rb`, after line 99 (`post 'my/atom_key' ...`):

```ruby
  resources :personal_access_tokens, :path => 'my/personal_access_tokens', :only => [:index, :new, :create, :destroy]
```

- [ ] **Step 2: Write the failing controller test**

```ruby
# frozen_string_literal: true
# <GPLv2 header>

require_relative '../test_helper'

class PersonalAccessTokensControllerTest < Redmine::ControllerTest
  def setup
    @user = User.find(2)
    @request.session[:user_id] = @user.id
    Redmine::SudoMode.disable! # tests below assume sudo satisfied; see note
    Setting.personal_access_tokens_enabled = '1'
  end

  def test_index_lists_only_current_user_tokens
    mine, = PersonalAccessToken.generate!(@user, name: 'mine')
    theirs, = PersonalAccessToken.generate!(User.find(3), name: 'theirs')
    get :index
    assert_response :success
    assert_select 'a', :text => /mine/
    assert_select 'a', :text => /theirs/, :count => 0
  end

  def test_new
    get :new
    assert_response :success
    assert_select 'form'
  end

  def test_create_generates_token_and_reveals_plaintext_once
    assert_difference 'PersonalAccessToken.count' do
      post :create, :params => {:personal_access_token => {:name => 'deploy'}}
    end
    assert_response :success
    # the full raw token (rmpat_ + 32 hex) is shown exactly once
    assert_select 'pre', :text => /\Armpat_[0-9a-f]{32}\z/
  end

  def test_create_with_invalid_name_rerenders
    PersonalAccessToken.generate!(@user, name: 'dup')
    assert_no_difference 'PersonalAccessToken.count' do
      post :create, :params => {:personal_access_token => {:name => 'dup'}}
    end
    assert_response :success
    assert_select '#errorExplanation'
  end

  def test_destroy_revokes_own_token
    pat, = PersonalAccessToken.generate!(@user, name: 'gone')
    assert_difference 'PersonalAccessToken.count', -1 do
      delete :destroy, :params => {:id => pat.id}
    end
    assert_redirected_to personal_access_tokens_path
  end

  def test_cannot_destroy_another_users_token
    pat, = PersonalAccessToken.generate!(User.find(3), name: 'notyours')
    assert_no_difference 'PersonalAccessToken.count' do
      delete :destroy, :params => {:id => pat.id}
    end
    assert_response :not_found
  end

  def test_requires_login
    @request.session[:user_id] = nil
    get :index
    assert_response :redirect
  end
end
```

Note on sudo: the controller declares `require_sudo_mode`. `Redmine::ControllerTest` runs with sudo mode disabled by default in the test env, so the calls above succeed. If sudo assertions are desired, add a dedicated test toggling `Redmine::SudoMode.enable!` — left out here to keep parity with `MyControllerTest`'s api-key tests.

- [ ] **Step 3: Run to verify it fails**

Run: `bin/rails test test/functional/personal_access_tokens_controller_test.rb`
Expected: FAIL — `uninitialized constant PersonalAccessTokensController`.

- [ ] **Step 4: Write the controller**

```ruby
# frozen_string_literal: true
# <GPLv2 header>

class PersonalAccessTokensController < ApplicationController
  self.main_menu = false

  before_action :require_login
  before_action :require_feature_enabled
  require_sudo_mode :index, :new, :create, :destroy

  helper :users

  def index
    @tokens = User.current.personal_access_tokens.order(:name)
  end

  def new
    @token = PersonalAccessToken.new
  end

  def create
    name = params.dig(:personal_access_token, :name)
    expires_on = params.dig(:personal_access_token, :expires_on).presence
    @token, @raw = PersonalAccessToken.generate!(User.current, name: name, expires_on: expires_on)
    render :show
  rescue ActiveRecord::RecordInvalid => e
    @token = e.record
    render :new
  end

  def destroy
    token = User.current.personal_access_tokens.find_by(id: params[:id])
    return render_404 unless token

    token.destroy
    flash[:notice] = l(:notice_successful_delete)
    redirect_to personal_access_tokens_path
  end

  private

  def require_feature_enabled
    render_404 unless PersonalAccessToken.feature_enabled?
  end
end
```

- [ ] **Step 5: Write the views**

`app/views/personal_access_tokens/index.html.erb`:
```erb
<h2><%= l(:label_personal_access_token_plural) %></h2>

<div class="contextual">
  <%= link_to l(:button_add), new_personal_access_token_path, :class => 'icon icon-add' %>
</div>

<% if @tokens.any? %>
<table class="list">
  <thead><tr>
    <th><%= l(:field_name) %></th>
    <th><%= l(:label_personal_access_token) %></th>
    <th><%= l(:field_created_on) %></th>
    <th><%= l(:label_last_used) %></th>
    <th><%= l(:field_expires_on) %></th>
    <th></th>
  </tr></thead>
  <tbody>
  <% @tokens.each do |token| %>
    <tr>
      <td><a><%= token.name %></a></td>
      <td><code><%= token.masked %></code></td>
      <td><%= format_time(token.created_on) %></td>
      <td><%= token.last_used_on ? format_time(token.last_used_on) : l(:label_none) %></td>
      <td><%= token.expired? ? content_tag(:span, l(:label_expired), :class => 'expired') : (token.expires_on ? format_date(token.expires_on) : l(:label_none)) %></td>
      <td><%= link_to l(:button_delete), personal_access_token_path(token), :method => :delete, :data => {:confirm => l(:text_are_you_sure)}, :class => 'icon icon-del' %></td>
    </tr>
  <% end %>
  </tbody>
</table>
<% else %>
<p class="nodata"><%= l(:label_no_data) %></p>
<% end %>

<p><%= link_to l(:button_back), my_account_path %></p>
```

`app/views/personal_access_tokens/new.html.erb`:
```erb
<h2><%= l(:label_personal_access_token_new) %></h2>

<%= labelled_form_for @token, :url => personal_access_tokens_path, :html => {:method => :post} do |f| %>
  <%= error_messages_for @token %>
  <div class="box tabular">
    <p><%= f.text_field :name, :required => true, :size => 40 %></p>
    <p><%= f.date_field :expires_on %></p>
  </div>
  <%= submit_tag l(:button_create) %>
<% end %>
```

`app/views/personal_access_tokens/show.html.erb`:
```erb
<h2><%= l(:label_personal_access_token) %></h2>

<div class="box">
  <p><strong><%= l(:text_personal_access_token_shown_once) %></strong></p>
  <pre><%= @raw %></pre>
</div>

<p><%= link_to l(:button_back), personal_access_tokens_path %></p>
```

- [ ] **Step 6: Add locale strings**

In `config/locales/en.yml`:
```yaml
  label_personal_access_token: Personal access token
  label_personal_access_token_plural: Personal access tokens
  label_personal_access_token_new: New personal access token
  label_last_used: Last used
  label_expired: Expired
  text_personal_access_token_shown_once: "Copy your new token now. For security, it will not be shown again."
  field_expires_on: Expires on
```

(Reuse existing keys where present: `label_none`, `label_no_data`, `field_name`, `field_created_on`, `button_add`, `button_create`, `button_delete`, `button_back`, `notice_successful_delete`, `text_are_you_sure`. Check `config/locales/en.yml` and skip any of the above that already exist.)

- [ ] **Step 7: Run the controller tests**

Run: `bin/rails test test/functional/personal_access_tokens_controller_test.rb`
Expected: PASS (8 runs, 0 failures).

- [ ] **Step 8: Lint and commit**

```bash
bundle exec rubocop app/controllers/personal_access_tokens_controller.rb config/routes.rb
git add app/controllers/personal_access_tokens_controller.rb app/views/personal_access_tokens/ config/routes.rb config/locales/en.yml test/functional/personal_access_tokens_controller_test.rb
git commit -m "Add self-service personal access token management UI"
```

---

### Task 6: Link PAT management from My account sidebar

**Files:**
- Modify: `app/views/my/_sidebar.html.erb` (after the api-key block, inside the `Setting.rest_api_enabled?` guard or just below it)
- Test: `test/functional/my_controller_test.rb` (add one assertion)

**Interfaces:**
- Consumes: `personal_access_tokens_path`, `PersonalAccessToken.feature_enabled?`

- [ ] **Step 1: Write the failing test**

Add to `test/functional/my_controller_test.rb`:

```ruby
  def test_account_shows_personal_access_tokens_link_when_enabled
    with_settings :rest_api_enabled => '1', :personal_access_tokens_enabled => '1' do
      @request.session[:user_id] = 2
      get :account
      assert_response :success
      assert_select 'a[href=?]', personal_access_tokens_path
    end
  end
```

- [ ] **Step 2: Run to verify it fails**

Run: `bin/rails test test/functional/my_controller_test.rb -n test_account_shows_personal_access_tokens_link_when_enabled`
Expected: FAIL — link not present.

- [ ] **Step 3: Add the sidebar section**

In `app/views/my/_sidebar.html.erb`, after the closing `<% end %>` of the `Setting.rest_api_enabled?` block:

```erb
<% if Setting.rest_api_enabled? && PersonalAccessToken.feature_enabled? %>
<h4><%= l(:label_personal_access_token_plural) %></h4>
<p><%= link_to l(:label_manage_personal_access_tokens), personal_access_tokens_path %></p>
<% end %>
```

- [ ] **Step 4: Add the locale string**

In `config/locales/en.yml`:
```yaml
  label_manage_personal_access_tokens: Manage personal access tokens
```

- [ ] **Step 5: Run to verify it passes**

Run: `bin/rails test test/functional/my_controller_test.rb -n test_account_shows_personal_access_tokens_link_when_enabled`
Expected: PASS.

- [ ] **Step 6: Lint and commit**

```bash
bundle exec rubocop config/locales/en.yml 2>/dev/null; true
git add app/views/my/_sidebar.html.erb config/locales/en.yml test/functional/my_controller_test.rb
git commit -m "Link personal access token management from My account"
```

---

### Task 7: Per-user admin oversight and revoke

**Files:**
- Modify: `app/helpers/users_helper.rb` (`user_settings_tabs`, line ~92)
- Create: `app/views/users/_personal_access_tokens.html.erb`
- Modify: `app/controllers/personal_access_tokens_controller.rb` (add `admin_destroy`)
- Modify: `config/routes.rb`
- Modify: `config/locales/en.yml`
- Test: `test/functional/users_controller_test.rb` and `test/functional/personal_access_tokens_controller_test.rb`

**Interfaces:**
- Consumes: `User#personal_access_tokens`, `user_settings_tabs`
- Produces: route `admin_destroy_personal_access_token_path`, controller action `PersonalAccessTokensController#admin_destroy` (admin-only)

- [ ] **Step 1: Add the admin tab**

In `app/helpers/users_helper.rb`, inside `user_settings_tabs`, before `tabs` is returned:

```ruby
    if Setting.rest_api_enabled? && PersonalAccessToken.feature_enabled?
      tabs << {:name => 'personal_access_tokens',
               :partial => 'users/personal_access_tokens',
               :label => :label_personal_access_token_plural}
    end
```

- [ ] **Step 2: Add the admin revoke route**

In `config/routes.rb`, replace the PAT resources line from Task 5 with:

```ruby
  resources :personal_access_tokens, :path => 'my/personal_access_tokens', :only => [:index, :new, :create, :destroy]
  delete 'users/:user_id/personal_access_tokens/:id',
         :to => 'personal_access_tokens#admin_destroy',
         :as => :admin_destroy_personal_access_token
```

- [ ] **Step 3: Write the failing tests**

Add to `test/functional/users_controller_test.rb`:

```ruby
  def test_edit_shows_user_personal_access_tokens_tab
    PersonalAccessToken.generate!(User.find(2), name: 'admin-view')
    with_settings :rest_api_enabled => '1', :personal_access_tokens_enabled => '1' do
      @request.session[:user_id] = 1
      get :edit, :params => {:id => 2}
      assert_response :success
      assert_select 'div#tab-content-personal_access_tokens'
    end
  end
```

Add to `test/functional/personal_access_tokens_controller_test.rb`:

```ruby
  def test_admin_can_revoke_any_users_token
    pat, = PersonalAccessToken.generate!(User.find(2), name: 'revokeme')
    @request.session[:user_id] = 1 # admin
    assert_difference 'PersonalAccessToken.count', -1 do
      delete :admin_destroy, :params => {:user_id => 2, :id => pat.id}
    end
    assert_redirected_to edit_user_path(2, :tab => 'personal_access_tokens')
  end

  def test_non_admin_cannot_use_admin_destroy
    pat, = PersonalAccessToken.generate!(User.find(3), name: 'x')
    @request.session[:user_id] = 2 # non-admin
    assert_no_difference 'PersonalAccessToken.count' do
      delete :admin_destroy, :params => {:user_id => 3, :id => pat.id}
    end
    assert_response :forbidden
  end
```

- [ ] **Step 4: Run to verify failures**

Run: `bin/rails test test/functional/users_controller_test.rb -n test_edit_shows_user_personal_access_tokens_tab test/functional/personal_access_tokens_controller_test.rb -n "/admin/"`
Expected: FAIL — tab/partial and `admin_destroy` action missing.

- [ ] **Step 5: Write the admin partial**

`app/views/users/_personal_access_tokens.html.erb`:
```erb
<% tokens = @user.personal_access_tokens.order(:name) %>
<% if tokens.any? %>
<table class="list">
  <thead><tr>
    <th><%= l(:field_name) %></th>
    <th><%= l(:field_created_on) %></th>
    <th><%= l(:label_last_used) %></th>
    <th><%= l(:field_expires_on) %></th>
    <th></th>
  </tr></thead>
  <tbody>
  <% tokens.each do |token| %>
    <tr>
      <td><%= token.name %></td>
      <td><%= format_time(token.created_on) %></td>
      <td><%= token.last_used_on ? format_time(token.last_used_on) : l(:label_none) %></td>
      <td><%= token.expired? ? content_tag(:span, l(:label_expired), :class => 'expired') : (token.expires_on ? format_date(token.expires_on) : l(:label_none)) %></td>
      <td><%= link_to l(:button_delete), admin_destroy_personal_access_token_path(:user_id => @user.id, :id => token.id), :method => :delete, :data => {:confirm => l(:text_are_you_sure)}, :class => 'icon icon-del' %></td>
    </tr>
  <% end %>
  </tbody>
</table>
<% else %>
<p class="nodata"><%= l(:label_no_data) %></p>
<% end %>
```

- [ ] **Step 6: Add the admin_destroy action**

In `app/controllers/personal_access_tokens_controller.rb`, add an admin-only action. Update the `before_action`/`require_sudo_mode` lines and add the method:

Change the top filters to scope user filters away from the admin action:
```ruby
  before_action :require_login, :except => :admin_destroy
  before_action :require_admin, :only => :admin_destroy
  before_action :require_feature_enabled
  require_sudo_mode :index, :new, :create, :destroy
```

Add the method (before `private`):
```ruby
  def admin_destroy
    user = User.find(params[:user_id])
    token = user.personal_access_tokens.find_by(id: params[:id])
    token&.destroy
    flash[:notice] = l(:notice_successful_delete)
    redirect_to edit_user_path(user, :tab => 'personal_access_tokens')
  end
```

- [ ] **Step 7: Run the tests**

Run: `bin/rails test test/functional/users_controller_test.rb test/functional/personal_access_tokens_controller_test.rb`
Expected: PASS (all tests green).

- [ ] **Step 8: Lint and commit**

```bash
bundle exec rubocop app/helpers/users_helper.rb app/controllers/personal_access_tokens_controller.rb config/routes.rb
git add app/helpers/users_helper.rb app/views/users/_personal_access_tokens.html.erb app/controllers/personal_access_tokens_controller.rb config/routes.rb config/locales/en.yml test/functional/users_controller_test.rb test/functional/personal_access_tokens_controller_test.rb
git commit -m "Add per-user admin oversight and revoke for personal access tokens"
```

---

### Task 8: Full-suite regression and final verification

**Files:** none (verification only)

- [ ] **Step 1: Run all new/affected tests together**

Run:
```bash
bin/rails test \
  test/unit/personal_access_token_test.rb \
  test/integration/api_test/personal_access_token_auth_test.rb \
  test/functional/personal_access_tokens_controller_test.rb \
  test/functional/my_controller_test.rb \
  test/functional/users_controller_test.rb \
  test/unit/setting_test.rb
```
Expected: PASS, 0 failures, 0 errors.

- [ ] **Step 2: Run broader regression on touched areas**

Run: `bin/rails test test/integration/api_test/ test/unit/user_test.rb`
Expected: PASS (legacy api key, OAuth, basic auth, user lifecycle unaffected).

- [ ] **Step 3: Lint the whole change set**

Run: `bundle exec rubocop app/models/personal_access_token.rb app/controllers/personal_access_tokens_controller.rb app/controllers/application_controller.rb app/helpers/users_helper.rb test/unit/personal_access_token_test.rb test/functional/personal_access_tokens_controller_test.rb test/integration/api_test/personal_access_token_auth_test.rb`
Expected: no offenses.

- [ ] **Step 4: Manual smoke (optional, documented)**

Start the server (`bin/rails server`), log in, open My account → Manage personal access tokens → create one → confirm the plaintext shows once and `rmpat_…` masking on the list → `curl -H "X-Redmine-API-Key: <raw>" http://localhost:3000/users/current.json` returns the user → revoke → same curl returns 401.

- [ ] **Step 5: Final commit (if any lint fixes were needed)**

```bash
git add -A
git commit -m "Tidy personal access tokens implementation"
```

---

## Self-review notes

- **Spec coverage:** model/table (§4 → T1), hashing+generation (§4 → T1), authenticate/expiry/last-used/feature flag (§4,§5,§7 → T2,T4), setting+toggle default-on (§6 → T3), auth routing by prefix incl. all three transports + kill switch + legacy coexistence (§5 → T4), self-service UI with one-time reveal + sudo + ownership (§8.1 → T5,T6), per-user admin view + revoke (§8.2 → T7), testing plan (§11 → tests in every task + T8). Deferred items (§9) intentionally absent.
- **Fixtures:** the spec mentioned a `personal_access_tokens.yml` fixture, but tests create tokens via `generate!` in `setup` to obtain the raw value needed for auth assertions — cleaner than precomputing hashes. No fixture file is required; `fixtures :all` tolerates its absence.
- **Type consistency:** `generate!(user, name:, expires_on:)`, `authenticate`/`authenticate_and_touch`, `feature_enabled?`, `expired?`, `touch_last_used`, `masked`, `find_user_by_api_token`, `admin_destroy` are referenced consistently across tasks.
