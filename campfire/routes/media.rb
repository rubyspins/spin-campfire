# frozen_string_literal: true

require_relative "../app"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/rooms"

module Campfire
  module MediaHelpers
    def disposition_header(kind, filename)
      clean = Store::Files.sanitize_filename(filename)
      ascii = clean.gsub(/[^\x20-\x7E]/, "_").gsub(/["\\;]/, "_")
      "#{kind}; filename=\"#{ascii}\"; filename*=UTF-8''#{Road.query_component(clean)}"
    end

    def blob_etag(blob, variant = "")
      Tokens.signature("#{blob.key}:#{blob.checksum}:#{variant}", "etag")
    end
  end

  class App < Road
    extend MediaHelpers

    # Message attachments: originals (inline when safe, download otherwise) and thumbnails.
    get "/attachments/:id(int)" do |id|
      attachment = Store::Files.find_attachment(id)
      not_found! if attachment.nil? || !Store::Rooms.member?(current_user_id, attachment.room_id)
      blob = attachment.blob
      if query["variant"].to_s == "thumb"
        thumb = Media.variant(blob, :thumb)
        not_found! if thumb.nil? || thumb.path.empty? || !File.file?(thumb.path)
        set_header "cache-control", "private, no-cache"
        set_header "content-disposition", disposition_header("inline", thumb.filename)
        etag blob_etag(thumb, "thumb")
        res.send_path(thumb.content_type, thumb.path)
        next nil
      end
      not_found! if blob.path.empty? || !File.file?(blob.path)
      safe = Media.inline_allowed?(blob.content_type)
      inline = query["inline"].to_s == "1" && safe
      served_type = safe ? blob.content_type : "application/octet-stream"
      set_header "cache-control", "private, no-cache"
      set_header "content-disposition", disposition_header(inline ? "inline" : "attachment", blob.filename)
      etag blob_etag(blob, inline ? "inline" : "download")
      res.send_path(served_type, blob.path)
      nil
    end

    get "/users/:token/avatar" do |token|
      user_id = Tokens.verify(token, "avatar").to_i
      person = user_id > 0 ? Store::Users.find(user_id) : nil
      not_found! if person.nil?
      blob = Store::Files.find_attached_blob("User", person.id, "avatar")
      if blob
        avatar = Media.variant(blob, :avatar)
        if avatar && !avatar.path.empty? && File.file?(avatar.path)
          set_header "cache-control", "public, max-age=1800, stale-while-revalidate=604800"
          etag blob_etag(avatar, "avatar")
          res.send_path(avatar.content_type, avatar.path)
          next nil
        end
      end
      if person.bot?
        public_file(Views.asset("default-bot-avatar.svg").delete_prefix("/"), "image/svg+xml", "public, max-age=1800, stale-while-revalidate=604800")
      else
        svg = Views.initials_svg(person)
        set_header "cache-control", "public, max-age=1800, stale-while-revalidate=604800"
        content_type "image/svg+xml"
        etag Tokens.signature(svg, "etag")
        res.body = svg
        nil
      end
    end

    get "/account/logo" do
      small = query["size"].to_s == "small"
      row = Store.row("SELECT id FROM accounts LIMIT 1", [])
      if row
        blob = Store::Files.find_attached_blob("Account", row["id"].to_i, "logo")
        if blob
          logo = Media.variant(blob, small ? :small_logo : :logo)
          if logo && !logo.path.empty? && File.file?(logo.path)
            set_header "cache-control", "public, max-age=300, stale-while-revalidate=604800"
            etag blob_etag(logo, small ? "small_logo" : "logo")
            res.send_path(logo.content_type, logo.path)
            next nil
          end
        end
      end
      name = small ? "logos/app-icon-192.png" : "logos/app-icon.png"
      public_file(Views.asset(name).delete_prefix("/"), "image/png", "public, max-age=300, stale-while-revalidate=604800")
    end
  end
end
