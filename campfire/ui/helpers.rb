require "road"
require_relative "assets"
require_relative "models"
require_relative "rich_text"
require_relative "message_fragments"
require_relative "translations"
require_relative "../sizes"

# Helpers for views/. Adapted from Campfire, copyright 37signals, LLC. MIT.
module Views
  extend self

  REACTIONS = [
    ["👍", "Thumbs up"], ["👏", "Clapping"], ["👋", "Waving hand"], ["💪", "Muscle"],
    ["❤️", "Red heart"], ["😂", "Face with tears of joy"], ["🎉", "Party popper"], ["🔥", "Fire"]
  ].freeze
  BROWSERS = [["safari", "17.2"], ["chrome", "120"], ["firefox", "121"], ["opera", "104"]].freeze
  INVOLVEMENT_LABELS = {
    "mentions" => "Notifying about @ mentions", "everything" => "Notifying about all messages",
    "nothing" => "Notifications are off", "invisible" => "Notifications are off and room invisible in sidebar"
  }.freeze
  AVATAR_COLORS = %w[
    #AF2E1B #CC6324 #3B4B59 #BFA07A #ED8008 #ED3F1C #BF1B1B #736B1E #D07B53
    #736356 #AD1D1D #BF7C2A #C09C6F #698F9C #7C956B #5D618F #3B3633 #67695E
  ].freeze
  EDITOR_ATTACHMENTS = "application/vnd.campfire.mention application/vnd.actiontext.opengraph-embed"
  EDITOR_ACTIONS = "lexxy:change->typing-notifications#start keydown->composer#submitByKeyboard:capture"
  DROP_ACTIONS = "dragenter->drop-target#dragenter dragover->drop-target#dragover drop->drop-target#drop"

  def asset(name) = Campfire::UI::Assets::PATHS.fetch(name)
  def symbol(name, alt, size) = symbol_image(name: name, alt: alt, size: size)
  def icon(name, size = 0, css = "", attributes = "") = image(name: name, size: size, css: css, attributes: attributes)
  def style_text(css) = css.gsub(%r{</style}i, "<\\/style")
  def emoji_only?(text) = text.match?(/\A(\p{Emoji_Presentation}|\p{Extended_Pictographic}|\u{FE0F})+\z/)
  def truncate(text, length) = text.length > length ? "#{text[0, length - 1]}…" : text
  def query(text) = Road.query_component(text)
  def attachment_content(file) = messages_attachment(file: file)

  def crc32(text)
    crc = 0xffffffff
    text.each_byte do |byte|
      crc ^= byte
      8.times { crc = crc.odd? ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
    end
    crc ^ 0xffffffff
  end

  def initials_avatar(user) = initials_svg(initials: user.initials, color: AVATAR_COLORS[crc32(user.id.to_s) % AVATAR_COLORS.length])

  def copies(text)
    %(data-controller="copy-to-clipboard" data-action="copy-to-clipboard#copy" data-copy-to-clipboard-success-class="btn--success" ) +
      %(data-copy-to-clipboard-content-value="#{Road.h(text)}")
  end

  def shares(url, title, text)
    %(hidden data-controller="web-share" data-action="web-share#share" data-web-share-url-value="#{Road.h(url)}" ) +
      %(data-web-share-text-value="#{Road.h(text)}" data-web-share-title-value="#{Road.h(title)}")
  end

  def shows_qr_code(url)
    path = "/qr_code/#{[url].pack("m0").tr("+/", "-_")}"
    %(href="#{path}" data-lightbox-target="image" data-action="lightbox#open" data-lightbox-url-value="#{path}")
  end

  def messages_list(messages, viewer_url)
    Campfire::UI::MessageFragments.render(messages, viewer_url) { |message| messages_message(message: message, base_url: viewer_url) }
  end

  def messages_list_by_ids(ids, viewer_url, version, loader, check_version)
    Campfire::UI::MessageFragments.render_ids(ids, viewer_url, version, loader, check_version) do |message|
      messages_message(message: message, base_url: viewer_url)
    end
  end

  def message_content(message)
    return attachment_content(message.attachment) unless message.attachment.nil?
    return messages_sound(sound: message.sound) unless message.sound.nil?

    messages_body(body: message.body)
  end
end
