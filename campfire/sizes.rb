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

      parse_size(ENV["MAX_ATTACHMENT_SIZE"].to_s) || (25 * 1024 * 1024)
    end

    # A size the way Rails' number_to_human_size writes it: "25 MB", "1.5 KB", "314 KB", "900 Bytes".
    # Three significant digits, units in 1024s, integer arithmetic so both runtimes agree.
    HUMAN_UNITS = %w[KB MB GB TB].freeze

    def human_size(bytes)
      return bytes == 1 ? "1 Byte" : "#{bytes} Bytes" if bytes < 1024

      unit, scale = size_unit(bytes)
      places = decimal_places(bytes, scale)
      shift = 10**places
      rounded = ((bytes * shift * 2) + scale) / (scale * 2)
      "#{rounded / shift}#{decimals(rounded % shift, places)} #{HUMAN_UNITS[unit]}"
    end

    # The largest unit bytes reaches, and that unit's size in bytes.
    private

    def size_unit(bytes)
      unit = 0
      scale = 1024
      while unit < HUMAN_UNITS.length - 1 && bytes >= scale * 1024
        scale *= 1024
        unit += 1
      end
      [unit, scale]
    end

    # Enough places for three significant digits.
    def decimal_places(bytes, scale)
      return 0 if bytes >= scale * 100

      bytes >= scale * 10 ? 1 : 2
    end

    # ".5" for a remainder of 50 in two places, "" when nothing is left after trailing zeros.
    def decimals(remainder, places)
      return "" if places.zero?

      digits = remainder.to_s.rjust(places, "0").sub(/0+\z/, "")
      digits.empty? ? "" : ".#{digits}"
    end
  end

  # Below the helpers, which they run at load.
  module Sizes
    MAX_ATTACHMENT_BYTES = max_file_bytes
    MAX_ATTACHMENT_LABEL = human_size(MAX_ATTACHMENT_BYTES)
  end
end
