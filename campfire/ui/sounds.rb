# Campfire's /play sounds. Copyright 37signals, LLC. MIT.
module Campfire
  module UI
    # A sound shows either text or, when image is set, a picture.
    Sound = Struct.new(:name, :text, :image, :width, :height)

    module Sounds
      extend self

      TEXTS = {
        "bell" => "🔔", "bezos" => "😆💭", "bueller" => "anyone?", "butts" => "👐 🚬", "cottoneyejoe" => "🎶🙉🎶 ",
        "crickets" => "hears crickets chirping", "dadgummit" => "dad gummit!! 🎣", "danielsan" => "🎆 🏆 🎆", "ballmer" => "developers!",
        "flawless" => "#flawless", "glados" => "🤖💢", "gogogo" => "Go, go, go!", "greyjoy" => "😖🎺", "guarantee" => "guarantees it 👌",
        "heygirl" => "✨💁✨", "honk" => "HONK", "horn" => "🐶 ✂️ 🐱", "horror" => "💀 💀 💀 💀 💀 💀 💀",
        "inconceivable" => "doesn't think it means what you think it means…", "letitgo" => "❄️👩❄️⛄️❄️", "live" => "is DOING IT LIVE",
        "makeitso" => "make it so 👉", "noooo" => "👸💀😒", "ohmy" => "raises an eyebrow 😏", "ohyeah" => "isn't playing by the rules",
        "rimshot" => "plays a rimshot", "rollout" => "is rolling out 🚗", "sax" => "🌇🎷🎶", "secret" => "found a secret area 🔑",
        "sexyback" => "🔞", "story" => "and now you know…", "tada" => "plays a fanfare 🎏", "tmyk" => "✨ ⭐️ The More You Know ✨ ⭐️",
        "totes" => "😁👍", "trololo" => "трололо", "trombone" => "plays a sad trombone", "unix" => "knows this 💻",
        "vuvuzela" => "======<() ~ ♪ ~♫", "whoomp" => "👏‼️😎", "wups" => "wups!", "yodel" => "📣🗻🙉"
      }.freeze
      IMAGES = {
        "56k" => ["sounds/56k.webp", 79, 33], "clowntown" => ["sounds/clowntown.webp", 210, 150],
        "curb" => ["sounds/curb.webp", 150, 101], "dangerzone" => ["sounds/dangerzone.webp", 157, 32],
        "deeper" => ["sounds/top.webp", 188, 80], "donotwant" => ["sounds/donotwant.webp", 150, 150],
        "drama" => ["sounds/drama.webp", 300, 16], "greatjob" => ["sounds/greatjob.webp", 79, 16],
        "loggins" => ["sounds/loggins.webp", 200, 151], "nyan" => ["sounds/nyan.webp", 36, 15],
        "pushit" => ["sounds/pushit.webp", 104, 15], "rumble" => ["sounds/rumble.webp", 220, 150],
        "what" => ["sounds/what.webp", 100, 131], "yay" => ["sounds/yay.webp", 103, 50], "yeah" => ["sounds/yeah.webp", 104, 15]
      }.freeze

      # The sound a "/play name" message asks for, or nil.
      def for(plain_text)
        return nil unless plain_text.start_with?("/play ")

        name = plain_text.delete_prefix("/play ")
        return Sound.new(name, TEXTS[name], "", 0, 0) if TEXTS.key?(name)

        image = IMAGES[name]
        image ? Sound.new(name, "", image[0], image[1], image[2]) : nil
      end
    end
  end
end
