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

require 'digest'

class PersonalAccessToken < ApplicationRecord
  PREFIX = 'rmpat_'

  belongs_to :user

  validates :name, presence: true, uniqueness: {scope: :user_id, case_sensitive: true}
  validates :token_hash, presence: true, uniqueness: {case_sensitive: true}
  validates :expires_on, presence: true
  validate :expiry_within_allowed_range, on: :create

  # Creates a token for +user+ and returns [record, raw_token].
  # The raw token is never persisted; only its SHA256 digest is stored.
  def self.generate!(user, name:, expires_on:)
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

  def self.max_lifetime_days
    Setting.personal_access_token_max_lifetime_days.to_i
  end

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
end
