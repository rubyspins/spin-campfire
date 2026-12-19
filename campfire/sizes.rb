# frozen_string_literal: true

module Campfire
  # Sizes as Rails Campfire reads and writes them, for MAX_ATTACHMENT_SIZE. Loaded by the store and
  # the views alike, so it needs nothing else.
  module Sizes
    extend self

    SIZE_UNITS = {"" => 1, "b" => 1, "kb" => 1024, "mb" => 1024 * 1024, "gb" => 1024 * 1024 * 1024}

    # A size as Rails Campfire reads MAX_ATTACHMENT_SIZE: 1048576, 314kb, 25MB or 1.5 GB, units in
    # 1024s. Nil for anything else and for 0, which means no limit there; here a request always has one.
    def parse_size(value)
      found = value.to_s.strip.downcase.match(/\A(\d+(?:\.\d+)?) *([kmg]?b)?\z/)
      return nil if found.nil?
      bytes = (found[1].to_f * SIZE_UNITS.fetch(found[2].to_s, 1)).floor
      bytes > 0 ? bytes : nil
    end

    # MAX_UPLOAD_BYTES, else Rails' MAX_ATTACHMENT_SIZE, else 25 MiB.
    def max_file_bytes
      own = ENV["MAX_UPLOAD_BYTES"].to_s
      return own.to_i unless own.empty?
      parse_size(ENV["MAX_ATTACHMENT_SIZE"].to_s) || 25 * 1024 * 1024
    end

    # A size the way Rails' number_to_human_size writes it: "25 MB", "1.5 KB", "314 KB", "900 Bytes".
    # Three significant digits, units in 1024s, integer arithmetic so both runtimes agree.
    def human_size(bytes)
      return bytes == 1 ? "1 Byte" : "#{bytes} Bytes" if bytes < 1024
      units = %w[KB MB GB TB]
      unit = 0
      scale = 1024
      while unit < units.length - 1 && bytes >= scale * 1024
        scale *= 1024
        unit += 1
      end
      places = bytes >= scale * 100 ? 0 : (bytes >= scale * 10 ? 1 : 2)
      shift = 10**places
      rounded = (bytes * shift * 2 + scale) / (scale * 2)
      whole = (rounded / shift).to_s
      fraction = places.zero? ? "" : (rounded % shift).to_s.rjust(places, "0").sub(/0+\z/, "")
      "#{whole}#{fraction.empty? ? "" : ".#{fraction}"} #{units[unit]}"
    end

    MAX_ATTACHMENT_BYTES = max_file_bytes
    MAX_ATTACHMENT_LABEL = human_size(MAX_ATTACHMENT_BYTES)
  end
end
