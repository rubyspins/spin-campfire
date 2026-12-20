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

    Avatar = Struct.new(:type, :etag, :body) do
      def bytesize = body.bytesize

      def write_avatar(response)
        response["cache-control"] = AVATAR_CACHING
        response.file(type, body)
      end
    end

    # Rendered avatars by link, kept until the database changes.
    AVATARS = SpinMemo::Cache.new(entries: 64, bytes: 4 * 1024 * 1024) { App::DATA_VERSION.version }

    # The event loop skips filters. Only reuse a session the normal GET filter
    # verified and an avatar the signed-link route already rendered. Neither
    # lookup populates its cache here. Both check the database version.
    def cached_avatar(request, response)
      path = request.path
      return false unless path.end_with?("/avatar")

      token = path.delete_prefix("/users/").delete_suffix("/avatar")
      return false if token.empty? || token.include?("/") || token.include?("%")

      return false unless verified_reader?(request)

      avatar = AVATARS.fetch(token) { next nil }
      return false unless avatar

      avatar.write_avatar(response)
      response["etag"] = %("#{avatar.etag}")
      true
    end

    def show_avatar(token)
      avatar = AVATARS.fetch(token) { avatar_for(Store::Users.find(Tokens.avatar_user(token))) }
      not_found! if avatar.nil?

      avatar.write_avatar(res)
      etag avatar.etag
      nil
    end

    # The person's picture, else the bot's default or their initials.
    def avatar_for(person)
      return nil if person.nil?

      picture = variant_of("User", person.id, :avatar)
      return Avatar.new(picture.content_type, blob_etag(picture, "avatar"), File.binread(picture.path)) if picture

      svg = person.bot? ? File.binread("#{FrontendHelpers::PUBLIC_DIR}#{Views.asset("default-bot-avatar.svg")}") : Views.initials_svg(person)
      Avatar.new("image/svg+xml", Tokens.signature(svg, "etag"), svg)
    end

    def show_logo(size)
      logo = variant_of("Account", Store[:accounts].get(:id).to_i, size)
      return send_blob(logo, size.to_s, LOGO_CACHING) if logo

      name = size == :small_logo ? "logos/app-icon-192.png" : "logos/app-icon.png"
      public_file(Views.asset(name).delete_prefix("/"), "image/png", LOGO_CACHING)
    end

    def show_thumbnail(id)
      thumb = Media.variant(attached_blob(id), :thumb)
      not_found! unless Store::Files.on_disk?(thumb)

      set_header "content-disposition", disposition_header("inline", thumb.filename)
      send_blob(thumb, "thumb", ATTACHMENT_CACHING)
    end

    # The original: a type that is safe to show, when asked for, else a download.
    def show_original(id, inline)
      blob = attached_blob(id)
      not_found! unless Store::Files.on_disk?(blob)

      safe = Media.inline_allowed?(blob.content_type)
      inline &&= safe
      set_header "content-disposition", disposition_header(inline ? "inline" : "attachment", blob.filename)
      send_blob(blob, inline ? "inline" : "download", ATTACHMENT_CACHING, safe ? blob.content_type : "application/octet-stream")
    end

    private

    # The file of an attachment in one of the reader's rooms.
    def attached_blob(id)
      attachment = Store::Files.find_attachment(id)
      not_found! if attachment.nil? || !Store::Rooms.member?(current_user_id, attachment.room_id)

      attachment.blob
    end

    def variant_of(type, id, size)
      blob = Store::Files.find_attached_blob(type, id, size == :avatar ? "avatar" : "logo")
      variant = blob && Media.variant(blob, size)
      variant if Store::Files.on_disk?(variant)
    end

    def send_blob(blob, variant, caching, type = blob.content_type)
      set_header "cache-control", caching
      etag blob_etag(blob, variant)
      res.send_path(type, blob.path)
      nil
    end

    def disposition_header(kind, filename)
      clean = Store::Files.sanitize_filename(filename)
      ascii = clean.gsub(/[^\x20-\x7E]/, "_").gsub(/["\\;]/, "_")
      "#{kind}; filename=\"#{ascii}\"; filename*=UTF-8''#{Road.query_component(clean)}"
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
