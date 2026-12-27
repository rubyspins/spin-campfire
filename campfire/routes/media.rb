require "spin_memo"
require_relative "../app"
require_relative "../media"
require_relative "../store/files"
require_relative "../store/rooms"

module Campfire
  module MediaHelpers
    AVATAR_CACHING = "public, max-age=1800, stale-while-revalidate=604800"
    ATTACHMENT_CACHING = "private, no-cache"
    LOGO_CACHING = "public, max-age=300, stale-while-revalidate=604800"

    Avatar = Struct.new(:type, :etag, :quoted_etag, :body) do
      def bytesize = body.bytesize

      def write_avatar(response)
        response["cache-control"] = AVATAR_CACHING
        response.file(type, body)
      end
    end

    def new_avatar(type, etag, body) = Avatar.new(type, etag, %("#{etag}"), body)

    AVATARS = SpinMemo::Cache.new(entries: 64, bytes: 4 * 1024 * 1024) { Store::ReadCache.version }

    # The event loop skips filters. Only reuse a session the normal GET filter
    # verified and an avatar the signed-link route already rendered, both checked
    # against one database-version read. Neither lookup populates its cache here.
    def cached_avatar(request, response)
      token = avatar_token_in(request.path)
      return false if token.empty?

      signed = request.cookie(Helpers::SESSION_COOKIE).to_s
      return false if signed.empty?

      version = Store::ReadCache.version
      return false if Helpers::READERS.read(reader_key(signed), version).nil?

      avatar = AVATARS.read(token, version)
      return false unless avatar

      avatar.write_avatar(response)
      response["etag"] = avatar.quoted_etag
      true
    end

    def show_avatar(token)
      avatar = AVATARS.fetch(token) { avatar_for(Store::Users.find(Tokens.avatar_user(token))) }
      not_found! if avatar.nil?

      avatar.write_avatar(res)
      etag avatar.etag
      nil
    end

    def avatar_for(person)
      return nil if person.nil?

      picture = variant_of("User", person.id, :avatar)
      return new_avatar(picture.content_type, blob_etag(picture, "avatar"), File.binread(picture.path)) if picture

      svg = person.bot? ? File.binread("#{FrontendHelpers::PUBLIC_DIR}#{Views.asset("default-bot-avatar.svg")}") : Views.initials_avatar(person)
      new_avatar("image/svg+xml", Tokens.signature(svg, "etag"), svg)
    end

    def show_logo(size)
      logo = variant_of("Account", Store[:accounts].get(:id).to_i, size)
      return send_blob(logo, size.to_s, LOGO_CACHING) if logo

      name = size == :small_logo ? "logos/app-icon-192.png" : "logos/app-icon.png"
      public_file(Views.asset(name).delete_prefix("/"), "image/png", LOGO_CACHING)
    end

    def show_thumbnail(id)
      thumb = Media.variant(attached_blob(id), :thumb)
      not_found! unless Store.files.on_disk?(thumb)

      set_header "content-disposition", SpinStorage.content_disposition("inline", thumb.filename)
      send_blob(thumb, "thumb", ATTACHMENT_CACHING)
    end

    def show_original(id, inline)
      blob = attached_blob(id)
      not_found! unless Store.files.on_disk?(blob)

      safe = SpinStorage::Media.inline_allowed?(blob.content_type)
      inline &&= safe
      set_header "content-disposition", SpinStorage.content_disposition(inline ? "inline" : "attachment", blob.filename)
      send_blob(blob, inline ? "inline" : "download", ATTACHMENT_CACHING, safe ? blob.content_type : "application/octet-stream")
    end

    private

    def avatar_token_in(path)
      return "" unless path.bytesize > 14 && path.end_with?("/avatar")

      token = path.byteslice(7, path.bytesize - 14)
      token.include?("/") || token.include?("%") ? "" : token
    end

    def attached_blob(id)
      attachment = Store.files.find_attachment(id)
      not_found! if attachment.nil? || !Store::Rooms.member?(current_user_id, attachment.room_id)

      attachment.blob
    end

    def variant_of(type, id, size)
      blob = Store.files.find(Store.db, type, id, size == :avatar ? "avatar" : "logo")
      variant = blob && Media.variant(blob, size)
      variant if Store.files.on_disk?(variant)
    end

    def send_blob(blob, variant, caching, type = blob.content_type)
      set_header "cache-control", caching
      etag blob_etag(blob, variant)
      res.send_path(type, blob.path)
      nil
    end

    def blob_etag(blob, variant) = Tokens.signature("#{blob.key}:#{blob.checksum}:#{variant}", "etag")
  end

  class App < Road
    extend MediaHelpers

    get("/attachments/:id(int)") { |id| query["variant"] == "thumb" ? show_thumbnail(id) : show_original(id, query["inline"] == "1") }
    get("/users/:token/avatar") { |token| show_avatar(token) }
    get("/account/logo") { show_logo(query["size"] == "small" ? :small_logo : :logo) }
  end
end
