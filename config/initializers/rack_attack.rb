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

# Rate limiting / brute-force protection for the REST API and the login form.
#
# Every limit is driven by a Setting (all default to 0 = off), so an admin
# can enable and tune them at runtime from Administration -> Settings with no
# restart. Each rule below is an independent throttle with its own limit and
# period; a request is checked against all of them and the first one exceeded
# returns 429 Too Many Requests.

require 'redmine/rate_limiting'

rl = Redmine::RateLimiting

# Engine-independent counter storage (defaults to Rails.cache). The store is
# resolved lazily on first use so the chosen cache backend is fully booted.
Rack::Attack.cache.store = rl.cache_store

# --- API: per IP address ---------------------------------------------------
Rack::Attack.throttle(
  'redmine/api/ip',
  limit: ->(_req) { rl.limit_for('api_ip') },
  period: ->(_req) { rl.period_for('api_ip') }
) do |req|
  req.ip if rl.rule_active?('api_ip') && rl.api_request?(req)
end

# --- API: per token (API key / Basic / Bearer) -----------------------------
Rack::Attack.throttle(
  'redmine/api/token',
  limit: ->(_req) { rl.limit_for('api_token') },
  period: ->(_req) { rl.period_for('api_token') }
) do |req|
  if rl.rule_active?('api_token') && rl.api_request?(req)
    rl.token_from(req)
  end
end

# --- API: per endpoint (method + normalized path) --------------------------
Rack::Attack.throttle(
  'redmine/api/endpoint',
  limit: ->(_req) { rl.limit_for('api_endpoint') },
  period: ->(_req) { rl.period_for('api_endpoint') }
) do |req|
  rl.endpoint_key(req) if rl.rule_active?('api_endpoint') && rl.api_request?(req)
end

# --- Login brute-force: per IP address -------------------------------------
Rack::Attack.throttle(
  'redmine/login/ip',
  limit: ->(_req) { rl.limit_for('login_ip') },
  period: ->(_req) { rl.period_for('login_ip') }
) do |req|
  req.ip if rl.rule_active?('login_ip') && rl.login_request?(req)
end

# --- Login brute-force: per username ---------------------------------------
Rack::Attack.throttle(
  'redmine/login/user',
  limit: ->(_req) { rl.limit_for('login_user') },
  period: ->(_req) { rl.period_for('login_user') }
) do |req|
  if rl.rule_active?('login_user') && rl.login_request?(req)
    rl.login_username(req)
  end
end

# --- 429 response ----------------------------------------------------------
# Returns a standard 429 with a Retry-After header. The body matches the
# request's API format (xml/json) when possible.
Rack::Attack.throttled_responder = lambda do |request|
  match_data = request.env['rack.attack.match_data'] || {}
  now = match_data[:epoch_time]
  period = match_data[:period]
  retry_after = period ? (period - (now % period)) : nil

  message = 'Too many requests. Please retry later.'
  if /\.xml\z/i.match?(request.path)
    content_type = 'application/xml'
    body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<errors>\n  <error>#{message}</error>\n</errors>\n"
  else
    content_type = 'application/json'
    body = %({"errors":[#{message.to_json}]}\n)
  end

  headers = {'Content-Type' => content_type}
  headers['Retry-After'] = retry_after.to_s if retry_after

  [429, headers, [body]]
end
