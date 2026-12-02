# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

module ZeroXDA::Market::TelegramBot
  # What Market tells Prism about an opening, and the one thing a person can do with it. The relay issues a
  # record of this kind whose subject names the notification; the button's press names the same subject.
  module PositionOffer
    RECORD_KIND = "market.position-opening"
    SUBJECT_PREFIX = "opening-"
    FOLLOW = "follow"

    def self.subject(notification_id) = "#{SUBJECT_PREFIX}#{notification_id}"
  end
end
