# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

require_relative '../test_helper'

class PersonalAccessTokenTest < ActiveSupport::TestCase
  def setup
    @user = User.find(2)
  end

  def test_generate_returns_record_and_raw_token
    pat, raw = PersonalAccessToken.generate!(@user, name: 'ci-deploy', expires_on: User.current.today + 30)
    assert pat.persisted?
    assert raw.start_with?('rmpat_')
    assert_equal 38, raw.length
  end

  def test_generate_stores_sha256_hash_and_suffix_not_raw
    pat, raw = PersonalAccessToken.generate!(@user, name: 'ci-deploy', expires_on: User.current.today + 30)
    assert_equal Digest::SHA256.hexdigest(raw), pat.token_hash
    assert_equal raw[-4, 4], pat.token_suffix
    assert_not_equal raw, pat.token_hash
  end

  def test_name_must_be_unique_per_user
    PersonalAccessToken.generate!(@user, name: 'dup', expires_on: User.current.today + 30)
    pat = PersonalAccessToken.new(user: @user, name: 'dup', token_hash: 'x' * 64,
                                  expires_on: User.current.today + 30)
    assert_not pat.valid?
    assert pat.errors[:name].present?
  end

  def test_same_name_allowed_for_different_users
    PersonalAccessToken.generate!(@user, name: 'shared', expires_on: User.current.today + 30)
    other, = PersonalAccessToken.generate!(User.find(3), name: 'shared', expires_on: User.current.today + 30)
    assert other.persisted?
  end

  def test_expires_on_cannot_be_in_the_past
    pat = PersonalAccessToken.new(user: @user, name: 'past', token_hash: 'y' * 64,
                                  expires_on: Date.yesterday)
    assert_not pat.valid?
    assert pat.errors[:expires_on].present?
  end

  def test_destroyed_with_user
    PersonalAccessToken.generate!(@user, name: 'orphan', expires_on: User.current.today + 30)
    assert_difference 'PersonalAccessToken.count', -1 do
      @user.destroy
    end
  end

  def test_expired_is_false_when_expiry_in_future
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    assert_not pat.expired?
  end

  def test_expired_true_after_expiry_date
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: Date.tomorrow)
    pat.update_column(:expires_on, Date.yesterday)
    assert pat.expired?
  end

  def test_authenticate_returns_user_for_valid_token
    _pat, raw = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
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
    _pat, raw = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    @user.update_column(:status, User::STATUS_LOCKED)
    assert_nil PersonalAccessToken.authenticate(raw)
  end

  def test_touch_last_used_sets_timestamp_when_nil
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    assert_nil pat.last_used_on
    pat.touch_last_used
    assert_not_nil pat.reload.last_used_on
  end

  def test_touch_last_used_is_throttled
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    pat.update_column(:last_used_on, Time.now)
    recent = pat.reload.last_used_on
    pat.touch_last_used
    assert_equal recent.to_i, pat.reload.last_used_on.to_i
  end

  def test_touch_last_used_updates_when_stale
    pat, = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    pat.update_column(:last_used_on, 1.hour.ago)
    pat.touch_last_used
    assert pat.reload.last_used_on > 1.minute.ago
  end

  def test_masked
    pat, raw = PersonalAccessToken.generate!(@user, name: 't', expires_on: User.current.today + 30)
    assert_equal "rmpat_…#{raw[-4, 4]}", pat.masked
  end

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
      assert_includes pat.errors[:expires_on], 'cannot be more than 365 days in the future'
    end
  end

  def test_no_cap_allows_far_future
    with_settings :personal_access_token_max_lifetime_days => '0' do
      pat, = PersonalAccessToken.generate!(@user, name: 'forever', expires_on: User.current.today + 4000)
      assert pat.persisted?
    end
  end
end
