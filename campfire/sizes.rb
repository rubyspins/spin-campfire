module Campfire
  # Sizes as Rails Campfire reads and writes them, for MAX_ATTACHMENT_SIZE.
  module Sizes
    extend self

    SIZE_UNITS = {"" => 1, "b" => 1, "kb" => 1024, "mb" => 1024 * 1024, "gb" => 1024 * 1024 * 1024}.freeze
    HUMAN_UNITS = %w[KB MB GB TB].freeze

    def parse_size(value)
      found = value.to_s.strip.downcase.match(/\A(\d+(?:\.\d+)?) *([kmg]?b)?\z/)
      return nil if found.nil?

      bytes = (found[1].to_f * SIZE_UNITS.fetch(found[2].to_s, 1)).floor
      bytes > 0 ? bytes : nil
    end

    def max_file_bytes
      own = ENV["MAX_UPLOAD_BYTES"].to_s
      own.empty? ? (parse_size(ENV["MAX_ATTACHMENT_SIZE"].to_s) || 25 * 1024 * 1024) : own.to_i
    end

    def human_size(bytes)
      return bytes == 1 ? "1 Byte" : "#{bytes} Bytes" if bytes < 1024

      unit = 0
      scale = 1024
      while unit < HUMAN_UNITS.length - 1 && bytes >= scale * 1024
        scale *= 1024
        unit += 1
      end
      places = if bytes >= scale * 100 then 0
               elsif bytes >= scale * 10 then 1
               else 2
               end
      shift = 10**places
      rounded = (bytes * shift * 2 + scale) / (scale * 2)
      "#{rounded / shift}#{decimals(rounded % shift, places)} #{HUMAN_UNITS[unit]}"
    end

    private

    def decimals(remainder, places)
      return "" if places.zero?

      digits = remainder.to_s.rjust(places, "0").sub(/0+\z/, "")
      digits.empty? ? "" : ".#{digits}"
    end
  end

  module Sizes
    MAX_ATTACHMENT_BYTES = max_file_bytes
    MAX_ATTACHMENT_LABEL = human_size(MAX_ATTACHMENT_BYTES)
  end
end
