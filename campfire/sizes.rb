require "spin_storage"

module Campfire
  # Sizes as Rails Campfire reads and writes them, for MAX_ATTACHMENT_SIZE.
  module Sizes
    extend self

    def parse_size(value) = SpinStorage.parse_size(value)
    def human_size(bytes) = SpinStorage.human_size(bytes)

    def max_file_bytes
      own = ENV["MAX_UPLOAD_BYTES"].to_s
      own.empty? ? (parse_size(ENV["MAX_ATTACHMENT_SIZE"].to_s) || 25 * 1024 * 1024) : own.to_i
    end

    MAX_ATTACHMENT_BYTES = max_file_bytes
    MAX_ATTACHMENT_LABEL = human_size(MAX_ATTACHMENT_BYTES)
  end
end
