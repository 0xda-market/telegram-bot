# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require "minitest/autorun"
require "open3"
require "rbconfig"

# Loads config.ru in a fresh process, as the server does. Unit tests require their own
# dependencies first, so only this catches a file that leans on an earlier require.
class BootTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  ENVIRONMENT = {
    "TELEGRAM_BOT_TOKEN" => "1:test", "TELEGRAM_BOT_USERNAME" => "test_bot", "TELEGRAM_WEBHOOK_SECRET" => "test",
    "PUBLIC_URL" => "https://bot.invalid", "MARKET_API_URL" => "http://127.0.0.1:9", "MARKET_API_TOKEN" => "test"
  }.freeze
  PILOT = {
    "DEPLOY_ENV" => "production", "TRADING_LAB_ORIGIN" => "http://127.0.0.1:9", "TRADING_LAB_TOKEN" => "test-token" * 4,
    "OKX_DEMO_SOCKET" => "/nonexistent/worker.sock"
  }.freeze

  def test_boots_with_the_minimum_configuration
    assert_boots(ENVIRONMENT)
  end

  def test_boots_in_production_with_the_pilot_configured_and_its_worker_absent
    assert_boots(ENVIRONMENT.merge(PILOT))
  end

  private

  def assert_boots(environment)
    script = 'require "rack"; Rack::Builder.parse_file("config.ru"); print "booted"'
    output, status = Open3.capture2e(environment, RbConfig.ruby, "-e", script, chdir: ROOT)
    assert status.success? && output.include?("booted"), output
  end
end
