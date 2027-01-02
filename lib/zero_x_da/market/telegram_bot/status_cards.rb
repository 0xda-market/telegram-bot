# frozen_string_literal: true

require_relative "namespace"

require_relative "i18n"
require_relative "bank_replay"
require_relative "../../trading_game/panel"

module ZeroXDA::Market::TelegramBot
    module StatusCards
      ACCOUNT_CALLBACK = "s:a"
      SERVERS_CALLBACK = "s:s"
      # Lead trader alert buttons (see BotLeadWatch): ws follow, wu unfollow, wk keep, wh hide.
      # wd / wr unfollow / follow again from /watch_list; wc clears every subscription; wv opens a candidate card and wm hides a candidate.
      # wg[:page] lists hidden candidates (routed below), and wj restores one to the recommendations.
      # wx / wo hide or restore the trader from its card.
      LEAD_WATCH_CALLBACK = /\Aw([suzdrvmjxo]):((?:[0-9A-Za-z]{16}|[0-9]{18}))\z/
      # wc asks to unfollow everyone, wy confirms it; both carry the revision of the list they were drawn from.
      LEAD_WATCH_BULK_CALLBACK = /\Aw([cy]):([0-9a-f]{16})\z/
      # o:<offer>:<ref> takes an offer a delivered message carried (see PrismDeliveryEndpoint).
      OFFER_CALLBACK = /\Ao:([a-z][a-z0-9_]{0,31}):([0-9]{1,18})\z/
      # k:<ref> is "I closed my copy" on a position card.
      COPY_CLOSED_CALLBACK = /\Ak:([0-9]{1,18})\z/
      LEAD_WATCH_BACK_CALLBACK = "wb"
      LEAD_WATCH_NOOP_CALLBACK = "wn"
      BUDGET_SUBSCRIPTIONS_CALLBACK = "wl"
      GAME_CALLBACK = ZeroXDA::TradingGame::Panel::CALLBACK

      private

      def handle_callback(callback)
        case callback.fetch("data").to_s
        when BankReplay::ACTION, BankReplay::PICK
          lead_watch_action(callback, "replay", nil)
        when ACCOUNT_CALLBACK
          refresh_account_status(callback)
        when SERVERS_CALLBACK
          refresh_servers(callback)
        when LEAD_WATCH_CALLBACK
          lead_watch_action(callback, Regexp.last_match(1), Regexp.last_match(2))
        when LEAD_WATCH_BULK_CALLBACK
          lead_watch_action(callback, Regexp.last_match(1), Regexp.last_match(2))
        when OFFER_CALLBACK
          offer_action(callback, Regexp.last_match(1), Regexp.last_match(2))
        when COPY_CLOSED_CALLBACK
          copy_closed_action(callback, Regexp.last_match(1))
        when /\Awg(?::(\d{1,4}))?\z/
          lead_watch_action(callback, "g", Regexp.last_match(1))
        when "wf"
          lead_watch_action(callback, "f", nil)
        when LEAD_WATCH_BACK_CALLBACK
          lead_watch_action(callback, "b", nil)
        when LEAD_WATCH_NOOP_CALLBACK
          lead_watch_action(callback, "n", nil)
        when /\Adigest:(details|hide):([1-9]\d{0,17})\z/
          lead_watch_action(callback, Regexp.last_match(1), Regexp.last_match(2))
        when /\Abank:(positions|traders|settings|screening)\z/
          lead_watch_action(callback, Regexp.last_match(1), nil)
        when BUDGET_SUBSCRIPTIONS_CALLBACK
          lead_watch_action(callback, "l", nil)
        when GAME_CALLBACK
          game_action(callback)
        else
          super
        end
      rescue PurchaseFlow::AccessDenied
        answer_callback(callback, text: t(:access_denied, locale: locale_for(callback)))
      end

      # Overridden by BotLeadWatch when Trading Lab alerts are configured.
      def lead_watch_action(callback, _action, _unique_code)
        answer_callback(callback)
      end

      # Overridden by BotGame; without it the press is only acknowledged.
      def game_action(callback)
        answer_callback(callback)
      end

      # Overridden by BotLeadWatch; without it the press is only acknowledged.
      def copy_closed_action(callback, _ref)
        answer_callback(callback)
      end

      # Overridden by BotLeadWatch; without it an offer press is only acknowledged.
      def offer_action(callback, _offer, _ref)
        answer_callback(callback)
      end

      def refresh_account_status(callback)
        locale = locale_for(callback)
        user = authenticate_callback_user(callback)
        chat_id = callback.fetch("message").fetch("chat").fetch("id")
        sync_commands(chat_id, user)
        replace_callback_message(
          callback,
          user_status_message(user),
          reply_markup: status_card_keyboard(ACCOUNT_CALLBACK, locale: locale)
        )
        answer_callback(callback)
      end

      def send_status_message(chat_id, user)
        send_message(
          chat_id,
          user_status_message(user),
          reply_markup: status_card_keyboard(ACCOUNT_CALLBACK, locale: current_locale)
        )
      end

      def client_role(user)
        user.fetch("attributes").fetch("role")
      end

      def status_card_keyboard(callback_data, locale:)
        {
          inline_keyboard: [
            [
              {
                text: t(:refresh_status, locale: locale),
                callback_data: callback_data
              }
            ]
          ]
        }
      end
    end

    Bot.prepend(StatusCards)
end
