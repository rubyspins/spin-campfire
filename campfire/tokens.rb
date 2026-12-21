require "road/signed"
require "spin_memo"
require_relative "rails_ids"

module Campfire
  # Signed values for avatar links, mentions, streams and transfers.
  module Tokens
    extend self

    SIGNER = Road::Signed.new(ENV.fetch("SECRET_KEY_BASE"), salt: "campfire.signed-identifiers.v1")
    AVATARS = SpinMemo::Slots.new(1024, bytes: 256)

    def generate(value, purpose, expires_at = 0) = SIGNER.generate(value, purpose, expires_at)
    def verify(token, purpose) = SIGNER.verify(token, purpose)
    def split(token) = SIGNER.split(token)
    def same?(one, other) = Road.secure_compare(one, other)
    def decode64(text) = SIGNER.decode64(text)
    def signature(payload, purpose) = SIGNER.signature(payload, purpose)
    def password_tail(digest) = digest.length >= 29 ? digest[19, 10].to_s : ""
    def mention(user_id) = RailsIds.mention_sgid(user_id)
    def avatar_token(user_id) = AVATARS.fetch(user_id) { generate(user_id.to_s, "avatar").freeze }

    def mentioned_user(sgid)
      id = RailsIds.mentioned_user(sgid)
      id > 0 ? id : verify(sgid, "mention").to_i
    end

    def avatar_user(token)
      id = token.start_with?("eyJfcmFpbHMi") ? RailsIds.avatar_user(token) : 0
      return id if id > 0

      id = verify(token, "avatar").to_i
      id > 0 ? id : RailsIds.avatar_user(token)
    end
  end
end
