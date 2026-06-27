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

class PersonalAccessTokensController < ApplicationController
  self.main_menu = false

  before_action :require_login, :except => :admin_destroy
  before_action :require_admin, :only => :admin_destroy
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

  def admin_destroy
    user = User.find_by(:id => params[:user_id])
    return render_404 unless user

    token = user.personal_access_tokens.find_by(id: params[:id])
    token&.destroy
    flash[:notice] = l(:notice_successful_delete)
    redirect_to edit_user_path(user, :tab => 'personal_access_tokens')
  end

  private

  def require_feature_enabled
    render_404 unless PersonalAccessToken.feature_enabled?
  end
end
