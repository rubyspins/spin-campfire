require "json"
require "spin_webpush"

module Campfire
  # Push notifications, on when VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY hold a P-256 key pair.
  module Push
    extend self

    EXCERPT = 200

    def read_keys
      SpinWebPush::Vapid.from_env
    rescue ArgumentError
      warn "Web Push is off: VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY are not a P-256 key pair"
      nil
    end

    VAPID = read_keys

    def enabled? = !VAPID.nil?
    def public_key = VAPID.nil? ? "" : VAPID.public_key
    def excerpt(text) = text.length > EXCERPT ? "#{text[0, EXCERPT - 1]}…" : text

    def notification(title, body, path, badge, room_id, sent_at)
      data = { "path" => path, "badge" => badge }
      data["room_id"] = room_id if room_id > 0
      data["at"] = sent_at if sent_at > 0
      JSON.generate({ "title" => title, "options" => { "body" => body, "icon" => "/account/logo", "data" => data } })
    end
  end
end
