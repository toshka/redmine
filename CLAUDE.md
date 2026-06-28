# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.


## Project

Redmine is a flexible project management web application built on Ruby on Rails. This checkout is the `6.1-stable` branch. Development happens upstream at https://www.redmine.org (not GitHub) — pull requests are not reviewed there; report issues on the official site. License: GPLv2.

- Ruby `>= 3.2.0, < 3.5.0`, Rails `7.2.3`.
- Supported databases: MySQL/MariaDB, PostgreSQL, SQLite3, SQL Server. The DB gem is selected dynamically by reading `config/database.yml` (see the bottom of the `Gemfile`), so that file must exist before `bundle install`.

## Common commands

```bash
# Setup
cp config/database.yml.example config/database.yml   # then edit credentials
cp config/configuration.yml.example config/configuration.yml
bundle install
bin/rails generate_secret_token
RAILS_ENV=production bin/rake db:migrate
RAILS_ENV=production REDMINE_LANG=en bin/rake redmine:load_default_data

# Run the app
bin/rails server

# Tests (minitest, not RSpec)
bin/rake test                         # full suite
bin/rake test:units
bin/rake test:functionals
bin/rake test:integration
bin/rake test:system                  # Capybara/Selenium browser tests
bin/rails test test/unit/issue_test.rb            # single file
bin/rails test test/unit/issue_test.rb:42         # single test by line
bin/rake redmine:plugins:test NAME=plugin_name    # a plugin's tests

# Lint
bundle exec rubocop                   # Ruby; config in .rubocop.yml + .rubocop_todo.yml
yarn stylelint "app/assets/stylesheets/**/*.css"  # CSS; .stylelintrc

# CI entry point (sets up DB, SCM fixtures, runs tests)
bin/rake ci
```

Tests run with `fixtures :all`, transactional tests, and `parallelize(workers: 1)` (do not assume parallel-safe tests). SCM (repository) tests require fixture repos created via `bin/rake test:scm:setup:all` and `test:scm:update`.

## Architecture

Standard Rails MVC (`app/models`, `app/controllers`, `app/views`, `app/helpers`, `app/jobs`, `app/validators`) plus two Redmine-specific layers under `lib/`:

### `lib/redmine/` — core framework
The `Redmine` module namespaces cross-cutting subsystems that the app builds on. Key ones to know before making changes:

- **Permissions & authorization** — `Redmine::AccessControl`. The full permission map is declared in `lib/redmine/preparation.rb` via `AccessControl.map { |map| map.permission :name, {controller => actions}, ... }`. Permissions are grouped into **project modules** (`map.project_module`). Adding a controller action almost always means registering it here, or it will be inaccessible. Roles aggregate permissions.
- **Menus** — `Redmine::MenuManager` (top, application, project, admin menus), populated in `preparation.rb`.
- **Plugins** — `Redmine::Plugin` / `Redmine::PluginLoader`. Plugins live in `plugins/` (gitignored), each registers itself with `Redmine::Plugin.register :name do ... end` in its `init.rb` (declaring permissions, menu items, settings, requirements). Generate a skeleton with `bin/rails generate redmine_plugin <Name>`.
- **Hooks** — `Redmine::Hook`. Plugins and views extend core behavior by listening to view/controller hooks instead of patching.
- **`acts_as_*` mixins** — in `lib/plugins/` (loaded as bundled engines): `acts_as_attachable`, `acts_as_customizable`, `acts_as_watchable`, `acts_as_searchable`, `acts_as_event`, `acts_as_activity_provider`, `acts_as_tree`. Models opt into shared behavior (attachments, custom fields, watchers, search indexing, activity feed) by calling these in the class body.
- **Custom fields** — `Redmine::FieldFormat` defines the pluggable field-type system used by `acts_as_customizable`.
- **SCM adapters** — `Redmine::Scm` wraps Subversion, Git, Mercurial, CVS, Bazaar, Filesystem behind a common interface for the repository browser.
- **Wiki/text formatting** — `Redmine::WikiFormatting` supports Textile and CommonMark (Markdown) via an HTML pipeline (`html-pipeline` + `sanitize`).
- **Other**: `Redmine::Export` (PDF via rbpdf, CSV), `Redmine::Twofa` (TOTP 2FA), `Redmine::Activity`, `Redmine::Notifiable`, `Redmine::SudoMode`, `Redmine::MyPage` (dashboard blocks), `Redmine::I18n`.

### `lib/redmine/preparation.rb`
The single place where the running app's permissions, project modules, and menus are wired together. Read this first to understand how a feature is exposed and authorized.

### Settings
Application settings are stored in the DB and accessed via the `Setting` model (cached; the test suite clears the cache in `teardown`). Defaults live in `config/settings.yml`.

### Frontend
Asset pipeline is **Propshaft** with **importmap-rails** (no webpack/node bundling). JS is Stimulus controllers under `app/javascript`; `requestjs-rails` for AJAX. Stylesheets are plain CSS in `app/assets/stylesheets`; themes live in `themes/`.

### Auth
Devise-style auth is custom (`AccountController`); supports LDAP (`net-ldap`), OAuth2 provider via **Doorkeeper**, API keys, and TOTP 2FA.

## Conventions

- All Ruby files start with `# frozen_string_literal: true` and the GPL license header. New files must include both.
- RuboCop excludes `plugins/`, `vendor/`, `lib/tasks/`, `lib/generators/**/templates/`, `db/schema.rb` — don't expect those to be linted.
- The default branch for upstream merges is `master`; this working branch is a stable release line (`6.1-stable`), so changes are typically backports.