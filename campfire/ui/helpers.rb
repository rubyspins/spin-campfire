# frozen_string_literal: true

require "road"
require_relative "assets"
require_relative "models"
require_relative "rich_text"
require_relative "translations"

# Helpers for views/. They return finished HTML, so insert them with <%==. Adapted from
# Campfire's helpers, copyright 37signals, LLC. MIT.
module Views
  REACTIONS = [
    ["👍", "Thumbs up"], ["👏", "Clapping"], ["👋", "Waving hand"], ["💪", "Muscle"],
    ["❤️", "Red heart"], ["😂", "Face with tears of joy"], ["🎉", "Party popper"], ["🔥", "Fire"]
  ].freeze
  BROWSERS = [["safari", "17.2"], ["chrome", "120"], ["firefox", "121"], ["opera", "104"]].freeze
  INVOLVEMENT_LABELS = {
    "mentions" => "Notifying about @ mentions",
    "everything" => "Notifying about all messages",
    "nothing" => "Notifications are off",
    "invisible" => "Notifications are off and room invisible in sidebar"
  }.freeze
  AVATAR_COLORS = %w[
    #AF2E1B #CC6324 #3B4B59 #BFA07A #ED8008 #ED3F1C #BF1B1B #736B1E #D07B53
    #736356 #AD1D1D #BF7C2A #C09C6F #698F9C #7C956B #5D618F #3B3633 #67695E
  ].freeze
  EDITOR_ATTACHMENTS = "application/vnd.campfire.mention application/vnd.actiontext.opengraph-embed"
  EDITOR_ACTIONS = "lexxy:change->typing-notifications#start keydown->composer#submitByKeyboard:capture"
  DROP_ACTIONS = "dragenter->drop-target#dragenter dragover->drop-target#dragover drop->drop-target#drop"

  def self.asset(name) = Campfire::UI::Assets::PATHS.fetch(name)

  # A decorative image. attributes is trusted HTML.
  def self.icon(name, size = 0, css = "", attributes = "")
    html = +%(<img src="#{asset(name)}" aria-hidden="true")
    html << %( width="#{size}" height="#{size}") if size > 0
    html << %( class="#{css}") unless css.empty?
    html << " " << attributes unless attributes.empty?
    html << ">"
  end

  # An image that stands for a word.
  def self.symbol(name, alt, size) = %(<img src="#{asset(name)}" alt="#{Road.h(alt)}" width="#{size}" height="#{size}">)

  def self.avatar(user, lazy = false)
    loading = lazy ? %( loading="lazy") : ""
    %(<a href="/users/#{user.id}" title="#{Road.h(user.title)}" class="btn avatar" data-turbo-frame="_top">) +
      %(<img src="#{user.avatar_url}" aria-hidden="true" width="48" height="48"#{loading}></a>)
  end

  # Zlib.crc32, without compiling all of zlib into the native binary for it.
  def self.crc32(text)
    crc = 0xffffffff
    text.each_byte do |byte|
      crc ^= byte
      8.times { crc = crc.odd? ? (crc >> 1) ^ 0xedb88320 : crc >> 1 }
    end
    crc ^ 0xffffffff
  end

  def self.initials_svg(user)
    color = AVATAR_COLORS[crc32(user.id.to_s) % AVATAR_COLORS.length]
    initials = user.initials
    spacing = initials.length >= 3 ? %(textLength="85%" lengthAdjust="spacingAndGlyphs") : ""
    %(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" class="avatar" aria-hidden="true">) +
      %(<rect width="100%" height="100%" rx="50" fill="#{color}"/><text x="50%" y="50%" fill="#FFFFFF" text-anchor="middle" dy="0.35em" #{spacing} ) +
      %(font-family="-apple-system, BlinkMacSystemFont, Segoe UI, Roboto, Helvetica, Arial, sans-serif" font-size="230" font-weight="800" letter-spacing="-5">) +
      %(#{Road.h(initials)}</text></svg>)
  end

  def self.account_logo(account, css = "")
    %(<figure class="account-logo avatar #{css}"><img src="#{account.logo_url}" alt="Account logo" width="300" height="300"></figure>)
  end

  def self.link_back(path)
    %(<a href="#{Road.h(path)}" class="btn">#{icon("arrow-left.svg", 20)}<span class="for-screen-reader">Go Back</span></a>)
  end

  # Attributes for a button that copies text.
  def self.copies(text)
    %(data-controller="copy-to-clipboard" data-action="copy-to-clipboard#copy" data-copy-to-clipboard-success-class="btn--success" ) +
      %(data-copy-to-clipboard-content-value="#{Road.h(text)}")
  end

  def self.shares(url, title, text)
    %(hidden data-controller="web-share" data-action="web-share#share" data-web-share-url-value="#{Road.h(url)}" ) +
      %(data-web-share-text-value="#{Road.h(text)}" data-web-share-title-value="#{Road.h(title)}")
  end

  # Attributes for a link that opens the QR code of url.
  def self.shows_qr_code(url)
    path = "/qr_code/#{[url].pack("m0").tr("+/", "-_")}"
    %(href="#{path}" data-lightbox-target="image" data-action="lightbox#open" data-lightbox-url-value="#{path}")
  end

  def self.translation_button(key)
    list = +""
    Campfire::UI::Translations::TEXTS.fetch(key).each do |pair|
      list << "<dt>#{pair[0]}</dt><dd class=\"margin-none\">#{Road.h(pair[1])}</dd>"
    end
    %(<details class="position-relative" data-controller="popup" data-action="keydown.esc->popup#close toggle->popup#toggle click@document->popup#closeOnClickOutside" data-popup-orientation-top-class="popup-orientation-top">) +
      %(<summary class="btn" tabindex="-1">#{icon("globe.svg", 20, "color-icon")}<span class="for-screen-reader">Translate</span></summary>) +
      %(<div class="language-list-menu shadow" data-popup-target="menu"><dl class="language-list">#{list}</dl></div></details>)
  end

  def self.turbo_stream_from(stream, channel = "Turbo::StreamsChannel")
    %(<turbo-cable-stream-source channel="#{channel}" signed-stream-name="#{Campfire::Tokens.generate(stream, "stream")}"></turbo-cable-stream-source>)
  end

  # attributes is trusted HTML: "maintain_scroll" keeps the reader where they are.
  def self.turbo_stream(action, target, content, attributes = "")
    %(<turbo-stream action="#{action}" target="#{Road.h(target)}" #{attributes}><template>#{content}</template></turbo-stream>)
  end

  def self.messages_list(messages, viewer_url)
    html = +""
    messages.each { |message| html << messages_message(message: message, base_url: viewer_url) }
    html
  end

  # Custom styles come from an administrator, but must not close the element.
  def self.style_text(css) = css.gsub(/<\/style/i, "<\\/style")

  def self.emoji_only?(text) = text.match?(/\A(\p{Emoji_Presentation}|\p{Extended_Pictographic}|\u{FE0F})+\z/)

  def self.truncate(text, length) = text.length > length ? "#{text[0, length - 1]}…" : text

  def self.query(text) = Road.query_component(text)

  def self.message_content(message)
    return attachment_content(message.attachment) unless message.attachment.nil?
    sound = message.sound
    return sound_content(sound) unless sound.nil?
    %(<div class="lexxy-content">#{Campfire::UI::RichText.render(message.body)}</div>)
  end

  def self.sound_content(sound)
    shown = sound.image.empty? ? Road.h(sound.text) : %(<img src="#{asset(sound.image)}" width="#{sound.width}" height="#{sound.height}" class="align--middle">)
    %(<div class="sound" data-controller="sound" data-action="messages:play->sound#play" data-sound-url-value="#{asset("#{sound.name}.mp3")}">) +
      %(<button class="btn btn--plain" data-action="sound#play">🔊</button>#{shown}</div>)
  end

  def self.attachment_content(file)
    return messages_attachment_link(file: file) unless file.video? || file.preview
    width = file.width
    height = file.height
    open = %(<div class="max-inline-size center overflow-clip">)
    if width > 0 && height > 0
      scale = [1.0, 1200.0 / width, 800.0 / height].min
      width = (width * scale).round
      height = (height * scale).round
      open = %(<div class="max-inline-size center flex overflow-clip" style="width: #{width / 2}px; aspect-ratio: #{width} / #{height};">)
    end
    thumbnail = "#{file.path}?variant=thumb"
    if file.video?
      poster = file.preview ? %( poster="#{thumbnail}") : ""
      return %(#{open}<video src="#{file.path}?inline=1"#{poster} controls preload="none" width="100%" height="100%" class="message__attachment"></video></div>)
    end
    size = width > 0 && height > 0 ? %( width="#{width}" height="#{height}") : ""
    %(#{open}<a href="#{file.path}?inline=1" class="flex" data-lightbox-target="image" data-action="lightbox#open" data-lightbox-url-value="#{file.path}">) +
      %(<img src="#{thumbnail}"#{size} class="message__attachment" loading="lazy"></a></div>)
  end
end
