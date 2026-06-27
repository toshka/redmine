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

class RateLimitingTest < Redmine::IntegrationTest
  fixtures :users, :email_addresses, :roles, :members, :member_roles,
           :projects, :enabled_modules, :issues, :trackers,
           :issue_statuses, :enumerations

  def setup
    # In the test environment the app cache is a NullStore, which would
    # disable rate limiting. Use a real in-memory store for the counters and
    # start each test from a clean slate.
    @original_store = Rack::Attack.cache.store
    Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
    Rack::Attack.reset!
    @original_enabled = Rack::Attack.enabled
    Rack::Attack.enabled = true
  end

  def teardown
    Rack::Attack.reset!
    Rack::Attack.cache.store = @original_store
    Rack::Attack.enabled = @original_enabled
  end

  def test_no_rate_limiting_by_default
    # rate_limiting_enabled defaults to 0
    with_settings :rate_limit_api_ip_limit => '1', :rate_limit_api_ip_period => '60' do
      5.times { get '/issues.json' }
      assert_not_equal 429, response.status
    end
  end

  def test_api_requests_are_throttled_per_ip
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_api_ip_limit => '2', :rate_limit_api_ip_period => '60' do
      2.times do
        get '/issues.json'
        assert_not_equal 429, response.status
      end
      get '/issues.json'
      assert_response :too_many_requests
      assert response.headers['Retry-After'].present?
      assert_equal 'application/json', response.headers['Content-Type']
    end
  end

  def test_api_requests_are_throttled_per_token
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_api_token_limit => '2', :rate_limit_api_token_period => '60' do
      headers = {'X-Redmine-API-Key' => 'abcd1234'}
      2.times do
        get '/issues.json', :headers => headers
        assert_not_equal 429, response.status
      end
      get '/issues.json', :headers => headers
      assert_response :too_many_requests
    end
  end

  def test_per_token_throttle_isolates_distinct_tokens
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_api_token_limit => '1', :rate_limit_api_token_period => '60' do
      get '/issues.json', :headers => {'X-Redmine-API-Key' => 'token-a'}
      assert_not_equal 429, response.status
      # A different token has its own bucket and is not affected.
      get '/issues.json', :headers => {'X-Redmine-API-Key' => 'token-b'}
      assert_not_equal 429, response.status
    end
  end

  def test_non_api_requests_are_not_affected_by_api_throttle
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_api_ip_limit => '1', :rate_limit_api_ip_period => '60' do
      5.times { get '/issues' }
      assert_not_equal 429, response.status
    end
  end

  def test_login_is_throttled_per_ip
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_login_ip_limit => '2', :rate_limit_login_ip_period => '60' do
      2.times do
        post '/login', :params => {:username => 'admin', :password => 'bad'}
        assert_not_equal 429, response.status
      end
      post '/login', :params => {:username => 'admin', :password => 'bad'}
      assert_response :too_many_requests
    end
  end

  def test_login_is_throttled_per_username
    with_settings :rate_limiting_enabled => '1',
                  :rate_limit_login_user_limit => '2', :rate_limit_login_user_period => '60' do
      2.times do
        post '/login', :params => {:username => 'jsmith', :password => 'bad'}
        assert_not_equal 429, response.status
      end
      post '/login', :params => {:username => 'jsmith', :password => 'bad'}
      assert_response :too_many_requests
    end
  end
end
