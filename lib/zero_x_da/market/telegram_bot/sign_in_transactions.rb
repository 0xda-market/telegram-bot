# frozen_string_literal: true
# © 2026 aiaiaiai · aiaiaiai.org

require_relative "namespace"

require "base64"
require "fileutils"
require "json"
require "openssl"
require "securerandom"

module ZeroXDA::Market::TelegramBot
  # The one-time, short-lived transactions of the chat sign-in: who asked
  # (Telegram account and chat, in which language), the nonce and the PKCE
  # verifier. The state in the authorization URL names one; taking it removes
  # it, so a callback spends it once. In a directory (the bot's state volume) a
  # transaction survives a restart; a file is named by a digest of its state,
  # never the state. Without a directory they live in this process only.
  class SignInTransactions
    TTL = 600
    STATE = /\A[A-Za-z0-9_-]{43}\z/
    SUFFIX = ".json"
    # A write or a take that died half-way leaves a temporary file; it is swept after this.
    ORPHAN_AGE = 3600

    Record = Data.define(:telegram_user_id, :chat_id, :locale, :nonce, :verifier, :created_at)

    def initialize(directory: nil, ttl: TTL, clock: -> { Time.now.utc })
      @directory = directory
      @ttl = ttl
      @clock = clock
      @memory = {}
      @lock = Mutex.new
      FileUtils.mkdir_p(@directory, mode: 0o700) if @directory
    end

    # Returns [state, record]: the state goes into the authorization URL.
    def create(telegram_user_id:, chat_id:, locale:)
      now = @clock.call.to_i
      record = Record.new(
        telegram_user_id: Integer(telegram_user_id.to_s, 10), chat_id: Integer(chat_id.to_s, 10),
        locale: locale.to_s, nonce: random, verifier: random, created_at: now
      )
      state = random
      write(name(state), JSON.generate("record" => record.to_h, "expires_at" => now + @ttl))
      [state, record]
    end

    # The record of a live state, at most once; nil for an unknown, spent or
    # expired state.
    def take(state)
      return nil unless STATE.match?(state.to_s)

      document = remove(name(state))
      return nil unless document

      entry = JSON.parse(document)
      return nil unless entry.fetch("expires_at") > @clock.call.to_i

      Record.new(**entry.fetch("record").transform_keys(&:to_sym))
    rescue JSON::ParserError, KeyError, ArgumentError, NoMethodError, TypeError
      nil
    end

    private

    def random = Base64.urlsafe_encode64(SecureRandom.bytes(32), padding: false)

    def name(state) = "#{OpenSSL::Digest::SHA256.hexdigest(state)}#{SUFFIX}"

    def write(name, document)
      return @lock.synchronize { prune_memory; @memory[name] = document } unless @directory

      prune_directory
      path = File.join(@directory, name)
      temporary = "#{path}.#{SecureRandom.hex(4)}.tmp"
      File.open(temporary, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(document) }
      File.rename(temporary, path)
    end

    # Renaming is atomic: of two callbacks with one state, only one gets it.
    def remove(name)
      return @lock.synchronize { @memory.delete(name) } unless @directory

      path = File.join(@directory, name)
      claimed = "#{path}.#{SecureRandom.hex(4)}.taken"
      begin
        File.rename(path, claimed)
      rescue Errno::ENOENT
        return nil
      end
      begin
        File.read(claimed)
      ensure
        delete(claimed)
      end
    end

    def prune_memory
      now = @clock.call.to_i
      @memory.delete_if { |_, document| JSON.parse(document).fetch("expires_at") <= now }
    end

    def prune_directory
      now = @clock.call.to_i
      Dir.children(@directory).each do |entry|
        path = File.join(@directory, entry)
        if entry.end_with?(SUFFIX)
          delete(path) if JSON.parse(File.read(path)).fetch("expires_at") <= now
        elsif File.mtime(path) < Time.now - ORPHAN_AGE
          delete(path)
        end
      rescue Errno::ENOENT
        nil
      rescue JSON::ParserError, KeyError, NoMethodError, TypeError
        # Written whole and renamed into place, so an unreadable one never becomes readable.
        delete(path)
      end
    end

    def delete(path)
      File.delete(path)
    rescue Errno::ENOENT
      nil
    end
  end
end
