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
    assert pat.errors[:expires_on].present?
  end

  def test_destroyed_with_user
    PersonalAccessToken.generate!(@user, name: 'orphan')
    assert_difference 'PersonalAccessToken.count', -1 do
      @user.destroy
    end
  end
end
