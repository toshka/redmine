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

require 'base64'

module Redmine
  # Helpers backing the Rack::Attack rate limiting configuration
  # (see config/initializers/rack_attack.rb).
  #
  # All limits are driven by Settings (default off) so they can be changed
  # at runtime from Administration -> Settings without a restart. The counter
  # storage is engine-independent: it defaults to Rails.cache but can be
  # overridden with config.redmine_rate_limit_cache_store in
  # config/application.rb (same options as config.cache_store).
  module RateLimiting
    # Rule keys used to look up the matching "rate_limit_<key>_limit" and
    # "rate_limit_<key>_period" settings.
    RULES = %w(api_ip api_token api_endpoint login_ip login_user).freeze

    class << self
      # Returns the ActiveSupport::Cache store used for rate limit counters.
      def cache_store
        @cache_store ||= build_cache_store
      end

      # Allows tests to reset the memoized store.
      def reset_cache_store!
        @cache_store = nil
      end

      # Master switch. When disabled, every throttle discriminator returns
      # nil and no request is ever limited.
      def enabled?
        Setting.rate_limiting_enabled?
      end

      # Returns the configured limit (max requests) for a rule, as an Integer.
      def limit_for(rule)
        Setting["rate_limit_#{rule}_limit"].to_i
      end

      # Returns the configured period (window in seconds) for a rule.
      def period_for(rule)
        Setting["rate_limit_#{rule}_period"].to_i
      end

      # A rule only throttles when rate limiting is enabled and both its
      # limit and period are positive. A limit of 0 disables the rule, so a
      # freshly installed Redmine performs no rate limiting at all.
      def rule_active?(rule)
        enabled? && limit_for(rule) > 0 && period_for(rule) > 0
      end

      # True for REST API requests (xml/json), matching
      # ApplicationController#api_request?. The format is taken from the path
      # extension or the +format+ query parameter; the request body is never
      # read so the downstream input stream is left untouched.
      def api_request?(request)
        %w(xml json).include?(request_format(request))
      end

      # True for a login form submission (POST /login).
      def login_request?(request)
        request.post? && request.path == '/login'
      end

      # Extracts the credential used as the per-token discriminator. Mirrors
      # ApplicationController#api_key_from_request and additionally covers
      # HTTP Basic (key as username) and OAuth Bearer tokens. The value is
      # only used as a stable bucket key and is never validated against the
      # database, so no DB lookup happens in the middleware.
      def token_from(request)
        key = query_params(request)['key']
        return key if key.present?

        header_key = request.get_header('HTTP_X_REDMINE_API_KEY')
        return header_key if header_key.present?

        auth = request.get_header('HTTP_AUTHORIZATION').to_s
        if /\ABasic /i.match?(auth)
          username = decode_basic_auth_username(auth)
          return username if username.present?
        elsif /\ABearer /i.match?(auth)
          token = auth.split(' ', 2).last
          return token if token.present?
        end
        nil
      end

      # Per-endpoint discriminator: groups requests by HTTP method and path
      # with the format suffix removed and numeric id segments collapsed, so
      # e.g. GET /issues/1.json and GET /issues/2.json share one bucket.
      def endpoint_key(request)
        path = request.path.sub(/\.(xml|json)\z/i, '')
        path = path.gsub(%r{/\d+(?=/|\z)}, '/:id')
        "#{request.request_method} #{path}"
      end

      # Username discriminator for the login throttle (case-insensitive).
      def login_username(request)
        username = query_params(request)['username'] || request.params['username']
        username.to_s.downcase.presence
      rescue StandardError
        nil
      end

      private

      def build_cache_store
        config =
          if Rails.application.config.respond_to?(:redmine_rate_limit_cache_store)
            Rails.application.config.redmine_rate_limit_cache_store
          end
        store = config ? ActiveSupport::Cache.lookup_store(config) : Rails.cache
        if store.is_a?(ActiveSupport::Cache::NullStore)
          Rails.logger.warn(
            'Redmine rate limiting is using a NullStore cache: limits will ' \
            'NOT be enforced. Configure config.redmine_rate_limit_cache_store ' \
            'or config.cache_store with a shared store (e.g. :mem_cache_store ' \
            'or :redis_cache_store).'
          )
        end
        store
      end

      def request_format(request)
        if request.path =~ /\.(xml|json)\z/i
          $1.downcase
        else
          query_params(request)['format']
        end
      end

      # Parses only the query string (GET params) to avoid consuming the
      # request body in middleware.
      def query_params(request)
        Rack::Utils.parse_query(request.query_string)
      rescue StandardError
        {}
      end

      def decode_basic_auth_username(auth)
        encoded = auth.split(' ', 2).last.to_s
        decoded = Base64.decode64(encoded)
        decoded.split(':', 2).first
      rescue StandardError
        nil
      end
    end
  end
end
