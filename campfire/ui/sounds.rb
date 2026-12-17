# frozen_string_literal: true

# Campfire's /play sounds. Copyright 37signals, LLC. MIT.
module Campfire
  module UI
    # A sound shows either text or, when image is set, a picture.
    Sound = Struct.new(:name, :text, :image, :width, :height)

    module Sounds
      extend self

      ALL = {
        "56k" => Sound.new("56k", "", "sounds/56k.webp", 79, 33),
        "bell" => Sound.new("bell", "🔔", "", 0, 0),
        "bezos" => Sound.new("bezos", "😆💭", "", 0, 0),
        "bueller" => Sound.new("bueller", "anyone?", "", 0, 0),
        "butts" => Sound.new("butts", "👐 🚬", "", 0, 0),
        "clowntown" => Sound.new("clowntown", "", "sounds/clowntown.webp", 210, 150),
        "cottoneyejoe" => Sound.new("cottoneyejoe", "🎶🙉🎶 ", "", 0, 0),
        "crickets" => Sound.new("crickets", "hears crickets chirping", "", 0, 0),
        "curb" => Sound.new("curb", "", "sounds/curb.webp", 150, 101),
        "dadgummit" => Sound.new("dadgummit", "dad gummit!! 🎣", "", 0, 0),
        "dangerzone" => Sound.new("dangerzone", "", "sounds/dangerzone.webp", 157, 32),
        "danielsan" => Sound.new("danielsan", "🎆 🏆 🎆", "", 0, 0),
        "deeper" => Sound.new("deeper", "", "sounds/top.webp", 188, 80),
        "ballmer" => Sound.new("ballmer", "developers!", "", 0, 0),
        "donotwant" => Sound.new("donotwant", "", "sounds/donotwant.webp", 150, 150),
        "drama" => Sound.new("drama", "", "sounds/drama.webp", 300, 16),
        "flawless" => Sound.new("flawless", "#flawless", "", 0, 0),
        "glados" => Sound.new("glados", "🤖💢", "", 0, 0),
        "gogogo" => Sound.new("gogogo", "Go, go, go!", "", 0, 0),
        "greatjob" => Sound.new("greatjob", "", "sounds/greatjob.webp", 79, 16),
        "greyjoy" => Sound.new("greyjoy", "😖🎺", "", 0, 0),
        "guarantee" => Sound.new("guarantee", "guarantees it 👌", "", 0, 0),
        "heygirl" => Sound.new("heygirl", "✨💁✨", "", 0, 0),
        "honk" => Sound.new("honk", "HONK", "", 0, 0),
        "horn" => Sound.new("horn", "🐶 ✂️ 🐱", "", 0, 0),
        "horror" => Sound.new("horror", "💀 💀 💀 💀 💀 💀 💀", "", 0, 0),
        "inconceivable" => Sound.new("inconceivable", "doesn't think it means what you think it means…", "", 0, 0),
        "letitgo" => Sound.new("letitgo", "❄️👩❄️⛄️❄️", "", 0, 0),
        "live" => Sound.new("live", "is DOING IT LIVE", "", 0, 0),
        "loggins" => Sound.new("loggins", "", "sounds/loggins.webp", 200, 151),
        "makeitso" => Sound.new("makeitso", "make it so 👉", "", 0, 0),
        "noooo" => Sound.new("noooo", "👸💀😒", "", 0, 0),
        "nyan" => Sound.new("nyan", "", "sounds/nyan.webp", 36, 15),
        "ohmy" => Sound.new("ohmy", "raises an eyebrow 😏", "", 0, 0),
        "ohyeah" => Sound.new("ohyeah", "isn't playing by the rules", "", 0, 0),
        "pushit" => Sound.new("pushit", "", "sounds/pushit.webp", 104, 15),
        "rimshot" => Sound.new("rimshot", "plays a rimshot", "", 0, 0),
        "rollout" => Sound.new("rollout", "is rolling out 🚗", "", 0, 0),
        "rumble" => Sound.new("rumble", "", "sounds/rumble.webp", 220, 150),
        "sax" => Sound.new("sax", "🌇🎷🎶", "", 0, 0),
        "secret" => Sound.new("secret", "found a secret area 🔑", "", 0, 0),
        "sexyback" => Sound.new("sexyback", "🔞", "", 0, 0),
        "story" => Sound.new("story", "and now you know…", "", 0, 0),
        "tada" => Sound.new("tada", "plays a fanfare 🎏", "", 0, 0),
        "tmyk" => Sound.new("tmyk", "✨ ⭐️ The More You Know ✨ ⭐️", "", 0, 0),
        "totes" => Sound.new("totes", "😁👍", "", 0, 0),
        "trololo" => Sound.new("trololo", "трололо", "", 0, 0),
        "trombone" => Sound.new("trombone", "plays a sad trombone", "", 0, 0),
        "unix" => Sound.new("unix", "knows this 💻", "", 0, 0),
        "vuvuzela" => Sound.new("vuvuzela", "======<() ~ ♪ ~♫", "", 0, 0),
        "what" => Sound.new("what", "", "sounds/what.webp", 100, 131),
        "whoomp" => Sound.new("whoomp", "👏‼️😎", "", 0, 0),
        "wups" => Sound.new("wups", "wups!", "", 0, 0),
        "yay" => Sound.new("yay", "", "sounds/yay.webp", 103, 50),
        "yeah" => Sound.new("yeah", "", "sounds/yeah.webp", 104, 15),
        "yodel" => Sound.new("yodel", "📣🗻🙉", "", 0, 0)
      }.freeze

      # The sound a "/play name" message asks for, or nil.
      def for(plain_text)
        return nil unless plain_text.start_with?("/play ")
        ALL[plain_text.delete_prefix("/play ")]
      end
    end
  end
end
