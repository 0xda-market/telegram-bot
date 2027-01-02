# frozen_string_literal: true

require_relative "test_helper"
require "digest"
require "minitest/mock"
require "zero_x_da/market/telegram_bot/telegram_api"

class TelegramMessageLifecycleTest < Minitest::Test
  TelegramAPI = ZeroXDA::Market::TelegramBot::TelegramAPI

  def test_vendored_lifecycle_matches_the_pinned_prism_bot_source
    path = File.expand_path("../lib/vendor/prism_bot/message_lifecycle.rb", __dir__)
    upstream = "aiaiaiai-org/prism-bot@8872106ee9f936b60500916afcadd9daab9cf3e5"
    assert_equal "2f7a15f4c5f338d423119fa3d0b8028bcc71f720926a87b3ea3e670b067d4232",
                 Digest::SHA256.file(path).hexdigest, "Expected the exact message_lifecycle.rb from #{upstream}"
  end

  def test_tracked_send_uses_an_override_of_send_message
    telegram = Class.new(TelegramAPI) do
      def send_message(chat_id:, text:)
        { "chat" => chat_id, "text" => text, "message_id" => 55 }
      end
    end.new(token: "123456:test-token")

    result = telegram.send_tracked_message(chat_id: 42, text: "Paper bank")
    assert_equal({ "chat" => 42, "text" => "Paper bank", "message_id" => 55 }, result)
  end

  def test_telegram_http_status_distinguishes_an_unavailable_chat_from_rate_limiting
    telegram = TelegramAPI.new(token: "123456:test-token")
    [
      [Net::HTTPForbidden, "403", "Forbidden: bot was blocked by the user", true, nil],
      [Net::HTTPBadRequest, "400", "Bad Request: chat not found", true, nil],
      [Net::HTTPTooManyRequests, "429", "Too Many Requests: retry after 35", false, 35]
    ].each do |response_type, status, description, unavailable, wait|
      response = response_type.new("1.1", status, description)
      response.define_singleton_method(:body) { JSON.generate({ ok: false, description: description, parameters: wait && { retry_after: wait } }.compact) }

      session = Net::HTTP.new("api.telegram.org")
      session.define_singleton_method(:request) { |_request| response }
      start = ->(*, **, &request) { request.call(session) }

      error = Net::HTTP.stub(:start, start) do
        assert_raises(TelegramAPI::Error) do
          telegram.edit_message_text(chat_id: 42, message_id: 55, text: "Paper bank")
        end
      end
      assert_equal unavailable, error.chat_unavailable?
      assert_equal [Integer(status), wait], [error.status, error.retry_after]
    end
  end
end
