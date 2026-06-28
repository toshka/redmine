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

class PersonalAccessTokensControllerTest < Redmine::ControllerTest
  def setup
    @user = User.find(2)
    @request.session[:user_id] = @user.id
    # Sudo mode is already disabled globally in test/test_helper.rb via
    # Redmine::SudoMode.disable! — no need to call it again here.
    Setting.rest_api_enabled = '1'
  end

  def test_index_lists_only_current_user_tokens
    mine, = PersonalAccessToken.generate!(@user, name: 'mine', expires_on: User.current.today + 30)
    theirs, = PersonalAccessToken.generate!(User.find(3), name: 'theirs', expires_on: User.current.today + 30)
    get :index
    assert_response :success
    assert_select 'table.list td', :text => /mine/
    assert_select 'table.list td', :text => /theirs/, :count => 0
  end

  def test_new
    get :new
    assert_response :success
    assert_select 'form'
  end

  def test_create_generates_token_and_reveals_plaintext_once
    assert_difference 'PersonalAccessToken.count' do
      post :create, :params => {:personal_access_token => {:name => 'deploy', :expires_on => (User.current.today + 30).to_s}}
    end
    assert_response :success
    # the full raw token (rmpat_ + 32 hex) is shown exactly once
    assert_select 'pre', :text => /\Armpat_[0-9a-f]{32}\z/
  end

  def test_create_with_invalid_name_rerenders
    PersonalAccessToken.generate!(@user, name: 'dup', expires_on: User.current.today + 30)
    assert_no_difference 'PersonalAccessToken.count' do
      post :create, :params => {:personal_access_token => {:name => 'dup', :expires_on => (User.current.today + 30).to_s}}
    end
    assert_response :success
    assert_select '#errorExplanation'
  end

  def test_destroy_revokes_own_token
    pat, = PersonalAccessToken.generate!(@user, name: 'gone', expires_on: User.current.today + 30)
    assert_difference 'PersonalAccessToken.count', -1 do
      delete :destroy, :params => {:id => pat.id}
    end
    assert_redirected_to personal_access_tokens_path
  end

  def test_cannot_destroy_another_users_token
    pat, = PersonalAccessToken.generate!(User.find(3), name: 'notyours', expires_on: User.current.today + 30)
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

  def test_rest_api_disabled_returns_404
    Setting.rest_api_enabled = '0'
    get :index
    assert_response :not_found
  end

  def test_admin_can_revoke_any_users_token
    pat, = PersonalAccessToken.generate!(User.find(2), name: 'revokeme', expires_on: User.current.today + 30)
    @request.session[:user_id] = 1 # admin
    assert_difference 'PersonalAccessToken.count', -1 do
      delete :admin_destroy, :params => {:user_id => 2, :id => pat.id}
    end
    assert_redirected_to edit_user_path(2, :tab => 'personal_access_tokens')
  end

  def test_non_admin_cannot_use_admin_destroy
    pat, = PersonalAccessToken.generate!(User.find(3), name: 'x', expires_on: User.current.today + 30)
    @request.session[:user_id] = 2 # non-admin
    assert_no_difference 'PersonalAccessToken.count' do
      delete :admin_destroy, :params => {:user_id => 3, :id => pat.id}
    end
    assert_response :forbidden
  end

  def test_admin_destroy_requires_login
    pat, = PersonalAccessToken.generate!(User.find(2), name: 'anon', expires_on: User.current.today + 30)
    @request.session[:user_id] = nil
    assert_no_difference 'PersonalAccessToken.count' do
      delete :admin_destroy, :params => {:user_id => 2, :id => pat.id}
    end
    assert_response :redirect
  end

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
end
