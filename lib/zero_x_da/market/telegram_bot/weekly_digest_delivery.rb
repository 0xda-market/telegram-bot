# frozen_string_literal: true

require "pstore"
require_relative "namespace"
require_relative "telegram_api"

module ZeroXDA::Market::TelegramBot
  # One approved preview issue from Hub. The caller supplies no Telegram destination.
  class WeeklyDigestDelivery
    # Who an issue goes to: admins alone for a test, or every broker and admin.
    AUDIENCES = {"admins" => %w[admin], "brokers" => %w[broker admin]}.freeze
    PRIVATE_CHAT = /\A[1-9][0-9]{0,15}\z/
    ARTIFACT_ID = /\Apreview-[0-9a-f]{64}\z/
    CONTEXT = {"workspace" => "market", "channel" => "weekly-digest-preview"}.freeze

    def initialize(market_api:, telegram_api: nil, receipts_path: nil, audience: "brokers")
      @roles = AUDIENCES.fetch(audience) { raise ArgumentError, "audience must be #{AUDIENCES.keys.join(" or ")}" }
      @market = market_api
      @telegram = telegram_api
      if receipts_path
        raise ArgumentError, "receipt path must not be empty" if receipts_path.empty?
        @claim_lock = "#{receipts_path}.lock"
        @receipts = PStore.new(receipts_path, true)
        @receipts.ultra_safe = true
      end
    end

    def preview(intent)
      issue(intent)
      {"eligible" => recipient_chats.size}
    end

    def deliver(intent)
      raise ArgumentError, "Telegram and durable receipt storage are required" unless @telegram && @receipts
      artifact_id, body = issue(intent)
      recipients = recipient_chats
      counts = {"eligible" => recipients.size, "sent" => 0, "already_attempted" => 0, "unconfirmed" => 0, "failed" => 0}
      recipients.each do |chat_id|
        key = "#{artifact_id}:#{chat_id}"
        unless claim(key)
          counts["already_attempted"] += 1
          next
        end
        begin
          answer = @telegram.send_message(chat_id: chat_id, text: body)
          if answer.is_a?(Hash) && answer["message_id"].is_a?(Integer) && answer["message_id"].positive?
            counts["sent"] += 1
          else
            counts["unconfirmed"] += 1
          end
        rescue TelegramAPI::Error => error
          if error.status
            # Telegram answered with a refusal, so nothing was sent: a later run may try this chat again.
            release(key)
            counts["failed"] += 1
          else
            # No answer may mean the message was already sent. Do not retry automatically.
            counts["unconfirmed"] += 1
          end
        end
      end
      counts
    end

    private

    def issue(intent)
      unless intent.is_a?(Hash) && intent["schema_version"] == "prism-porter.delivery-intent.v1" &&
             intent["artifact_kind"] == "trading.weekly-digest" && intent["logical_context"] == CONTEXT &&
             ARTIFACT_ID.match?(intent["artifact_id"].to_s) && intent.dig("presentation", "format") == "plain_text"
        raise ArgumentError, "expected a Hub market weekly digest preview"
      end
      chunks = intent["chunks"]
      chunk = chunks.first if chunks.is_a?(Array) && chunks.size == 1
      body = chunk["text"] if chunk.is_a?(Hash) && chunk.values_at("position", "total") == [1, 1]
      unless body.is_a?(String) && !body.strip.empty? && body.length <= 4096 && body.valid_encoding?
        raise ArgumentError, "weekly digest preview must fit in one message"
      end
      [intent.fetch("artifact_id"), body]
    end

    def recipient_chats
      @market.active_users.filter_map do |profile|
        attributes = profile.fetch("attributes")
        chat = attributes["telegram_chat_id"].to_s
        if attributes["status"] == "active" && @roles.include?(attributes["role"]) &&
           PRIVATE_CHAT.match?(chat) && attributes["telegram_user_id"].to_s == chat
          chat
        end
      end.uniq
    end

    def release(key)
      File.open(@claim_lock, File::RDWR | File::CREAT, 0o600) do |lock|
        raise IOError, "could not lock receipt store" unless lock.flock(File::LOCK_EX)
        @receipts.transaction { @receipts.delete(key) }
      end
    end

    def claim(key)
      File.open(@claim_lock, File::RDWR | File::CREAT, 0o600) do |lock|
        raise IOError, "could not lock receipt store" unless lock.flock(File::LOCK_EX)
        @receipts.transaction do
          next false if @receipts.root?(key)
          @receipts[key] = true
          true
        end
      end
    end
  end
end
