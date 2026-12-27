# Prints every template with sample data, each after a "=== NAME" line. spec/views_spec.rb
# runs it on CRuby and as a native program, and checks and compares the output.
require_relative "../campfire/ui/helpers"
require_relative "../campfire/views"

module Sample
  UI = Campfire::UI
  NOW = "2026-01-02 03:04:05.678901"
  EDGE = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 Edg/126.0.0.0"
  IPHONE = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

  def self.person(id, name, bio: "", role: 0, status: 0)
    UI::Person.new(id: id, name: name, bio: bio, email: "person#{id}@example.test", role: role, status: status, updated_at: NOW)
  end

  ADA = person(1, "Ada <Lovelace>", bio: "Counts & \"notes\"", role: 1)
  EVE = person(2, "Eve Online Marie")
  BAN = person(3, "Banned Bob", status: 2)
  GONE = person(4, "Gone Gail", status: 1)
  BOT = person(5, "Bender", role: 2)

  def self.room(id, name, type, users = [ADA].drop(1))
    room = UI::Room.new(id: id, name: name, type: type, creator_id: 1, updated_at: NOW)
    room.users = users
    room
  end

  OPEN = room(1, "All & sundry", "Rooms::Open")
  CLOSED = room(2, "Private", "Rooms::Closed")
  DIRECT = room(3, "", "Rooms::Direct", [ADA, EVE])
  GROUP = room(4, "", "Rooms::Direct", [ADA, EVE, BOT, BAN])
  NEW_OPEN = UI::Room.new
  NEW_CLOSED = UI::Room.new(type: "Rooms::Closed")

  def self.account(logo)
    account = UI::Account.new(name: "Analytical <Engines>", join_code: "abcd-efgh", custom_styles: logo ? "a { color: red } </style>" : "", updated_at: NOW)
    account.logo_attached = logo
    account.admins_create_rooms = logo
    account.owner_name = ADA.name
    account.owner_email = ADA.email
    account
  end

  def self.page(user, logo = false, agent = EDGE)
    UI::Page.new(account: account(logo), user: user, base_url: "http://campfire.test", user_agent: agent)
  end

  def self.message(id, body, text, room = OPEN)
    UI::Message.new(id: id, client_message_id: "client-#{id}", body: body, plain_text: text, created_at: NOW, updated_at: NOW, creator: ADA, room: room)
  end

  def self.file(id, name, type, width, height, preview)
    message = message(id, "", "")
    message.attachment = UI::Attachment.new(id: id, filename: name, content_type: type, width: width, height: height, preview: preview)
    message
  end

  # Resolves mentions the way the app does, from this file's people.
  class People
    def find(id) = [ADA, EVE].find { |person| person.id == id }
  end
  UI::RichText.people = People.new

  MENTION = %(<p>Hi <action-text-attachment sgid="#{EVE.mention_sgid}" content-type="application/vnd.campfire.mention"></action-text-attachment> and ) +
            %(<action-text-attachment sgid="forged" content-type="application/vnd.campfire.mention"></action-text-attachment></p>)
  EMBED = %(<p>https://example.com/page</p><action-text-attachment content-type="application/vnd.actiontext.opengraph-embed" ) +
          %(href="https://example.com/page" url="https://example.com/a.png" filename="A &lt;title&gt;" caption="About"></action-text-attachment>)
  # Rails keeps the link when anything, even a space, follows it, and empties a Trix div around it.
  SPACED = %(<p><a href="https://example.com/page">https://example.com/page</a></p> ) +
           %(<action-text-attachment content-type="application/vnd.actiontext.opengraph-embed" href="https://example.com/page" filename="Spaced"></action-text-attachment>)
  TWEET = %(<div>https://x.com/a/status/1?s=2<action-text-attachment content-type="application/vnd.actiontext.opengraph-embed" ) +
          %(href="https://twitter.com/a/status/1" filename="Tweet" caption="Said"></action-text-attachment></div>)
  TABLE = %(<figure class="lexxy-content__table-wrapper"><table><tbody><tr><td colspan="2">cell</td></tr></tbody></table></figure>)
  TEXT = message(1, "<p>Hello <strong>猫</strong> see https://example.com/a?b=1&amp;c=2, or www.example.org.</p><pre>https://left.alone</pre>", "Hello 猫")
  TEXT.boosts << UI::Boost.new(id: 1, message_id: 1, content: "👍", booster: EVE)
  TEXT.boosts << UI::Boost.new(id: 2, message_id: 1, content: "<nice>", booster: ADA)
  IMAGE = file(6, "cat <1>.png", "image/png", 2400, 1000, true)
  MESSAGES = [
    TEXT, message(2, "<p>🎉🔥</p>", "🎉🔥"), message(3, "<p>/play tada</p>", "/play tada"), message(4, "<p>/play nyan</p>", "/play nyan"),
    message(5, MENTION, "Hi"), IMAGE, file(7, "clip.mp4", "video/mp4", 640, 480, false), file(8, "notes.txt", "text/plain", 0, 0, false),
    message(9, EMBED, "https://example.com/page"), message(10, %(<p onclick="x">a<script>alert(1)</script><a href="javascript:x">b</a></p>), "ab"),
    message(11, "<p>direct</p>", "direct", DIRECT), message(12, SPACED, "https://example.com/page"), message(13, TWEET, "https://x.com/a/status/1"),
    message(14, TABLE, "cell")
  ].freeze
end

def show(name, html)
  puts "=== #{name}", html
end

ADA = Sample::ADA
EVE = Sample::EVE
BOT = Sample::BOT
OPEN = Sample::OPEN
CLOSED = Sample::CLOSED
DIRECT = Sample::DIRECT
TEXT = Sample::TEXT
admin = Sample.page(ADA, true)
member = Sample.page(EVE)
phone = Sample.page(EVE, false, Sample::IPHONE)
desktop = admin.platform
BOT.rooms = [OPEN]
BOT.webhook_url = "https://example.com/hook?a=1&b=2"

# Exercise fragment hits and invalidation on both runtimes, independent of which
# server process receives an HTTP request.
def fragment(message, base_url, html) = Campfire::UI::MessageFragments.render([message], base_url) { html }

sample = Sample.message(91, "<p>first</p>", "first")
origin = admin.base_url
fragment(sample, origin, "original")
raise "missed fragment" unless fragment(sample, origin, "miss") == "original"

edited = Sample.message(91, "<p>second</p>", "first")
raise "stale body" unless fragment(edited, origin, "edited") == "edited"
raise "wrong origin" unless fragment(edited, "https://example.org", "https") == "https"

other = Sample.message(91 + Campfire::UI::MessageFragments::COUNT, "<p>second</p>", "first")
raise "wrong message" unless fragment(other, "https://example.org", "other") == "other"

[TEXT, Sample::IMAGE, Sample.message(92, Sample::MENTION, "Hi"), Sample.message(93, "private", "private", DIRECT)].each do |cached|
  fragment(cached, origin, "cached")
  raise "missed cached message" unless fragment(cached, origin, "miss") == "cached"
end
boosted = Sample.message(95, "<p>b</p>", "b")
boosted.boosts << Campfire::UI::Boost.new(id: 1, message_id: 95, content: "👍", booster: EVE)
fragment(boosted, origin, "one-boost")
boosted2 = Sample.message(95, "<p>b</p>", "b")
boosted2.boosts << Campfire::UI::Boost.new(id: 2, message_id: 95, content: "🔥", booster: EVE)
raise "stale boost" unless fragment(boosted2, origin, "two-boost") == "two-boost"

attached = Sample.message(96, "", "a.png")
attached.attachment = Campfire::UI::Attachment.new(id: 1, filename: "a.png", content_type: "image/png", width: 10, height: 10, preview: true)
fragment(attached, origin, "att-1")
attached2 = Sample.message(96, "", "b.png")
attached2.attachment = Campfire::UI::Attachment.new(id: 1, filename: "b.png", content_type: "image/png", width: 10, height: 10, preview: true)
raise "stale attachment" unless fragment(attached2, origin, "att-2") == "att-2"

direct_room = Campfire::UI::Room.new(id: 9, name: "", type: "Rooms::Direct", creator_id: 1)
direct_room.users = [ADA, EVE]
direct_msg = Sample.message(97, "hi", "hi", direct_room)
fragment(direct_msg, origin, "dir-1")
direct_room2 = Campfire::UI::Room.new(id: 9, name: "", type: "Rooms::Direct", creator_id: 1)
direct_room2.users = [ADA, Campfire::UI::Person.new(id: 2, name: "Evelyn")]
raise "stale direct room" unless fragment(Sample.message(97, "hi", "hi", direct_room2), origin, "dir-2") == "dir-2"

large = Sample.message(94, "large", "large")
fragment(large, origin, "x" * (Campfire::UI::MessageFragments::MAX_BYTES + 1))
raise "oversize fragment" unless fragment(large, origin, "small") == "small"

pair = Campfire::UI::MessageFragments.render([sample, large], origin) { |message| "<#{message.id}>" }
raise "wrong order" unless pair == "<91>small"

show "accounts/_help_contact", Views.accounts_help_contact(account: admin.account)
show "accounts/_invite", Views.accounts_invite(page: admin)
show "accounts/_invite member", Views.accounts_invite(page: member)
show "accounts/bots/_bot", Views.accounts_bots_bot(bot: BOT, base_url: admin.base_url)
show "accounts/bots/_command", Views.accounts_bots_command(image: "attachment.svg", text: "curl 'a'", label: "Label", copy: "Copy")
show "accounts/bots/_form", Views.accounts_bots_form(bot: BOT)
show "accounts/bots/edit", Views.accounts_bots_edit(bot: BOT)
show "accounts/bots/index", Views.accounts_bots_index(bots: [BOT], base_url: admin.base_url)
show "accounts/bots/new", Views.accounts_bots_new(bot: Campfire::UI::Person.new)
show "accounts/custom_styles/edit", Views.accounts_custom_styles_edit(account: admin.account)
show "accounts/edit", Views.accounts_edit(page: admin, administrators: [ADA], members: [EVE, Sample::BAN], next_page: 2)
show "accounts/edit member", Views.accounts_edit(page: member, administrators: [ADA], members: [EVE])
show "accounts/edit/_footer", Views.accounts_edit_footer
show "accounts/edit/_nav", Views.accounts_edit_nav(page: admin)
show "accounts/users/_next_page_container", Views.accounts_users_next_page_container(number: 2)
show "accounts/users/_user", Views.accounts_users_user(user: EVE, viewer: ADA)
show "action_text/_opengraph_embed", Views.action_text_opengraph_embed(embed: Campfire::UI::RichText::Embed.new("https://example.com/", "https://example.com/a.png", "Title", "Text"))
show "autocompletable/users/index", Views.autocompletable_users_index(users: [ADA, EVE])
show "first_runs/show", Views.first_runs_show
page = Sample.page(ADA, true)
page.title = "A <title>"
page.body_class = "sidebar"
page.notice = "Saved"
page.nav = Views.rooms_show_nav(page: page, room: OPEN)
page.footer = Views.rooms_show_composer(room: OPEN)
page.sidebar = Views.users_sidebars_placeholder
show "layouts/application", Views.layouts_application(page: page, content: Views.welcome_show(user: ADA))
show "layouts/_lightbox", Views.layouts_lightbox
show "layouts/_nav_start", Views.layouts_nav_start(content: Views.link_back(path: "/rooms/1"))
show "messages/_actions", Views.messages_actions(message: TEXT, url: "http://campfire.test/rooms/1/@1")
show "messages/_actions file", Views.messages_actions(message: Sample::IMAGE, url: "http://campfire.test/rooms/1/@6")
show "messages/_attachment_link", Views.messages_attachment_link(file: Sample::IMAGE.attachment)
[["image", Sample::IMAGE], ["video", Sample.file(12, "clip <2>.mp4", "video/mp4", 1920, 1080, true)],
 ["pdf", Sample.file(13, "plan <3>.pdf", "application/pdf", 618, 800, true)], ["audio", Sample.file(14, "song <4>.mp3", "audio/mpeg", 0, 0, false)],
 ["other", Sample.file(15, "notes.txt", "text/plain", 0, 0, false)]].each do |kind, message|
  show "messages/_attachment #{kind}", Views.messages_attachment(file: message.attachment)
end
show "messages/_mention_prompt", Views.messages_mention_prompt(room_id: 1)
Sample::MESSAGES.each { |message| show "messages/_message #{message.id}", Views.messages_message(message: message, base_url: admin.base_url) }
show "messages/_presentation", Views.messages_presentation(message: TEXT)
show "messages/_template", Views.messages_template(user: ADA)
show "messages/boosts/_boost", Views.messages_boosts_boost(boost: TEXT.boosts[0])
show "messages/boosts/_boosts", Views.messages_boosts_boosts(message: TEXT)
show "messages/boosts/new", Views.messages_boosts_new(message: TEXT, user: ADA)
show "messages/edit", Views.messages_edit(message: Sample::MESSAGES[4])
show "messages/edit embed", Views.messages_edit(message: Sample::MESSAGES[8])
show "messages/edit file", Views.messages_edit(message: Sample::IMAGE)
show "messages/room_not_found", Views.messages_room_not_found
show "messages/_unrenderable", Views.messages_unrenderable
[["edge", desktop], ["iphone", phone.platform]].each do |pair|
  show "pwa/_browser_settings #{pair[0]}", Views.pwa_browser_settings(platform: pair[1], base_url: admin.base_url)
  show "pwa/_install_instructions #{pair[0]}", Views.pwa_install_instructions(platform: pair[1])
  show "pwa/_system_settings #{pair[0]}", Views.pwa_system_settings(platform: pair[1])
end
show "rooms/_edit", Views.rooms_edit(page: admin, room: OPEN, form: "form")
show "rooms/_everyone", Views.rooms_everyone(path: "/rooms/opens/new", on: true, label: "Label", manages: true)
show "rooms/_form", Views.rooms_form(user: EVE, room: OPEN, access: "access")
show "rooms/_new", Views.rooms_new(form: "form")
show "rooms/_search", Views.rooms_search
show "rooms/closeds/_access", Views.rooms_closeds_access(user: ADA, room: CLOSED, selected: [ADA], unselected: [EVE])
show "rooms/closeds/_user", Views.rooms_closeds_user(person: EVE, selected: true, manages: true, fixed: false)
show "rooms/closeds/edit", Views.rooms_closeds_edit(page: admin, room: CLOSED, selected: [ADA], unselected: [EVE])
show "rooms/closeds/new", Views.rooms_closeds_new(page: admin, room: Sample::NEW_CLOSED, users: [ADA, EVE])
show "rooms/directs/edit", Views.rooms_directs_edit(page: admin, room: DIRECT)
show "rooms/directs/new", Views.rooms_directs_new
show "rooms/involvements/_bell", Views.rooms_involvements_bell(page: admin, room: OPEN)
show "rooms/involvements/_button", Views.rooms_involvements_button(room: DIRECT)
show "rooms/involvements/show", Views.rooms_involvements_show(room: OPEN)
show "rooms/opens/_access", Views.rooms_opens_access(user: ADA, room: OPEN, users: Array.new(21, EVE))
show "rooms/opens/_user", Views.rooms_opens_user(person: EVE, manages: true)
show "rooms/opens/edit", Views.rooms_opens_edit(page: admin, room: OPEN, users: [ADA, EVE])
show "rooms/opens/new", Views.rooms_opens_new(page: admin, room: Sample::NEW_OPEN, users: [ADA, EVE])
show "rooms/show", Views.rooms_show(page: admin, room: OPEN, messages: [TEXT], welcome: true)
show "rooms/show/_composer", Views.rooms_show_composer(room: OPEN)
show "rooms/show/_head", Views.rooms_show_head(room: OPEN)
show "rooms/show/_invitation", Views.rooms_show_invitation(page: admin)
show "rooms/show/_nav", Views.rooms_show_nav(page: admin, room: DIRECT)
show "searches/_recent", Views.searches_recent(searches: ["a & b"])
show "searches/index", Views.searches_index(messages: [TEXT], base_url: admin.base_url)
show "searches/index/_footer", Views.searches_index_footer(query: "a & b", back: "/rooms/1")
show "searches/index/_nav", Views.searches_index_nav(query: "a & b", count: 1, searches: ["a & b"])
show "searches/index/_sidebar", Views.searches_index_sidebar(searches: ["a & b"])
show "sessions/incompatible_browser", Views.sessions_incompatible_browser
show "sessions/new", Views.sessions_new(page: admin, email: "a@example.test")
show "sessions/new", Views.sessions_new(page: admin, can_reset: true)
show "sessions/password_resets/new", Views.sessions_password_resets_new(page: admin)
show "sessions/password_resets/new", Views.sessions_password_resets_new(page: admin, alert: "That link has expired.")
show "sessions/password_resets/show", Views.sessions_password_resets_show(page: admin, token: "token", email: "a@example.test")
show "mailers/password_reset", Views.mailers_password_reset(account: admin.account, user: Sample::ADA, base_url: "https://chat.example.com", url: "https://chat.example.com/session/password_resets/token")
show "sessions/transfers/show", Views.sessions_transfers_show(token: "token")
show "users/_ban_button", Views.users_ban_button(user: Sample::BAN)
show "users/_mention", Views.users_mention(user: EVE)
show "users/_nametag", Views.users_nametag(heading: "", avatar_label: "Label", avatar_alt: "", button_icon: "check.svg")
show "users/autocompletables/_template", Views.users_autocompletables_template
show "users/new", Views.users_new(account: admin.account)
show "users/new/_nav", Views.users_new_nav
show "users/profiles/_membership", Views.users_profiles_membership(room: DIRECT, user: ADA)
show "users/profiles/_transfer", Views.users_profiles_transfer(user: EVE, viewer: ADA, base_url: admin.base_url)
show "users/profiles/_color_scheme", Views.users_profiles_color_scheme(page: admin)
show "users/profiles/show", Views.users_profiles_show(page: admin, shared: [OPEN], directs: [DIRECT])
show "users/profiles/show/_nav", Views.users_profiles_show_nav(page: admin)
subscription = Campfire::UI::PushSubscription.new(id: 1, endpoint: "https://push.example.test/1", user_agent: Sample::IPHONE)
show "users/push_subscriptions/_push_subscription", Views.users_push_subscriptions_push_subscription(subscription: subscription)
show "users/push_subscriptions/index", Views.users_push_subscriptions_index(subscriptions: [subscription])
[ADA, EVE, Sample::BAN, Sample::GONE, BOT].each { |person| show "users/show #{person.id}", Views.users_show(page: admin, user: person) }
show "users/show/_nav", Views.users_show_nav(page: admin, user: ADA)
show "users/sidebars/_placeholder", Views.users_sidebars_placeholder
show "users/sidebars/rooms/_direct", Views.users_sidebars_rooms_direct(room: DIRECT, user: ADA)
show "users/sidebars/rooms/_direct group", Views.users_sidebars_rooms_direct(room: Sample::GROUP, user: ADA)
show "users/sidebars/rooms/_direct_placeholder", Views.users_sidebars_rooms_direct_placeholder(user: EVE)
show "users/sidebars/rooms/_shared", Views.users_sidebars_rooms_shared(room: OPEN)
show "users/sidebars/show", Views.users_sidebars_show(page: admin, directs: [DIRECT], shared: [OPEN], people: [BOT])
show "welcome/show", Views.welcome_show(user: ADA)

# The small partials that others are made of.
show "_avatar", Views.avatar(user: Sample::ADA)
show "_avatar lazy", Views.avatar(user: Sample::ADA, lazy: true)
show "_account_logo", Views.account_logo(account: Sample.account(true), css: "center")
show "_link_back", Views.link_back(path: "/rooms/1?a=1&b=2")
show "_image", Views.icon("globe.svg", 20, "color-icon", "hidden")
show "_image plain", Views.icon("globe.svg")
show "_symbol_image", Views.symbol("globe.svg", "A \"globe\"", 20)
show "_initials_svg", Views.initials_avatar(Sample::ADA)
show "_initials_svg three", Views.initials_avatar(Sample::EVE)
show "_translation_button", Views.translation_button(key: "room_name")
show "_turbo_stream", Views.turbo_stream(action: "append", target: "a\"b", content: "<p>Hi</p>", attributes: "maintain_scroll")
show "_turbo_stream empty", Views.turbo_stream(action: "remove", target: "message_1")
show "_turbo_stream_from", Views.turbo_stream_from(stream: "rooms")
show "messages/_body", Views.messages_body(body: "<div>Hello <b>you</b></div>")
show "messages/_sound", Views.messages_sound(sound: Campfire::UI::Sound.new("56k", "", "sounds/56k.webp", 79, 33))
show "messages/_sound text", Views.messages_sound(sound: Campfire::UI::Sound.new("trombone", "plays <a> tune", "", 0, 0))
