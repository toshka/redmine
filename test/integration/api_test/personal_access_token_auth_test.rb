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
    assert_equal @user.id, response.parsed_body['user']['id']
  end

  def test_auth_via_http_basic
    get '/users/current.json',
        :headers => {'Authorization' => ActionController::HttpAuthentication::Basic.encode_credentials(@raw, 'x')}
    assert_response :success
    assert_equal @user.id, response.parsed_body['user']['id']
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
    assert_equal @user.id, response.parsed_body['user']['id']
  end

  def test_last_used_is_updated
    assert_nil @pat.last_used_on
    get '/users/current.json', :headers => {'X-Redmine-API-Key' => @raw}
    assert_not_nil @pat.reload.last_used_on
  end
end
