require "json"
require "securerandom"
require "vips"
require_relative "media"
require_relative "store/files"

module Campfire
  # Stills of videos and PDFs, like Rails' previewers: ffmpeg's first frame of a video and
  # pdftoppm's first page of a PDF, kept as the attachment's thumbnail variant.
  module Preview
    extend self

    TIMEOUT = 10.0
    MAX_FRAME_PIXELS = 40_000_000 # an 8K frame fits
    MAX_STILL_BYTES = 16 * 1024 * 1024
    MAX_MEMORY = 1 << (RUBY_PLATFORM.include?("darwin") ? 62 : 30)
    SCALE = "scale=w='min(1200,iw)':h='min(800,ih)':force_original_aspect_ratio=decrease"
    DEMUXERS = {"video/mp4" => "mov", "video/quicktime" => "mov", "video/webm" => "matroska"}.freeze

    class Failed < StandardError; end
    Still = Struct.new(:path, :width, :height)

    # The still's blob, made at most once per blob, or nil.
    def make(blob)
      digest = Media.thumb_digest
      existing = Store::Files.find_variant_blob(blob.id, digest)
      return existing if Store::Files.on_disk?(existing)
      return nil unless Media.previewable?(blob.content_type) && Store::Files.on_disk?(blob)

      Store.make_directory(Store::Files.root)
      base = File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}")
      store_still(blob, digest, still_from(blob, base))
    rescue Failed, Vips::Error, SystemCallError => e
      warn "Posted #{blob.filename.inspect} without a preview: #{e.message.lines.first.to_s.chomp}"
      nil
    ensure
      cleanup(base) if base
    end

    private

    def cleanup(base) = %w[png webp].each { |ext| Store::Files.delete_file("#{base}.#{ext}") }

    def still_from(blob, base)
      frame = "#{base}.png"
      if blob.content_type == "application/pdf"
        run("pdftoppm", "-f", "1", "-l", "1", "-singlefile", "-cropbox", "-scale-to", "1200", "-png", blob.path, base)
      else
        run("ffmpeg", "-nostdin", "-v", "error", "-threads", "1", "-filter_threads", "1", "-protocol_whitelist", "file",
          "-max_pixels", MAX_FRAME_PIXELS.to_s, "-f", DEMUXERS.fetch(blob.content_type), "-i", blob.path, "-map", "0:v:0",
          "-frames:v", "1", "-an", "-sn", "-dn", "-vf", SCALE, "-f", "image2", "-c:v", "png", "-y", frame)
      end
      shrink(frame, "#{base}.webp")
    end

    def shrink(frame, target)
      raise Failed, "no still" unless File.file?(frame)
      raise Failed, "still over #{MAX_STILL_BYTES} bytes" if File.size(frame) > MAX_STILL_BYTES

      image = Vips::Image.new_from_file("#{frame}[fail-on=error]")
      raise Failed, "still of #{image.width}x#{image.height}" unless Media.dimensions_allowed?(image.width, image.height)

      thumb = image.thumbnail_image(1200, height: 800, size: :down)
      thumb.write_to_file(target)
      Still.new(target, thumb.width, thumb.height)
    end

    def store_still(blob, digest, still)
      staged = Store::Files.stage_path(still.path, filename: Media.variant_filename(blob.filename, "webp"), content_type: "image/webp")
      meta = {"identified" => true, "analyzed" => true, "width" => still.width, "height" => still.height}
      made = Store::Files.store_variant(blob.id, digest, staged, meta)
      if blob.metadata["width"].to_i <= 0 || blob.metadata["height"].to_i <= 0
        Store::Files.update_metadata(blob.id, blob.metadata.merge("width" => made.metadata["width"].to_i, "height" => made.metadata["height"].to_i))
      end
      made
    end

    def run(name, *args)
      pid = Process.spawn(name, *args, in: File::NULL, out: File::NULL, err: File::NULL, rlimit_cpu: TIMEOUT.to_i, rlimit_as: MAX_MEMORY)
      wait_for(name, pid)
    rescue SystemCallError
      raise Failed, "#{name} is not installed"
    end

    def wait_for(name, pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      loop do
        done = Process.waitpid2(pid, Process::WNOHANG)
        return (raise Failed, "#{name} failed" unless done[1].success?) unless done.nil?

        stop(name, pid) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.02
      end
    end

    def stop(name, pid)
      Process.kill("KILL", pid)
    rescue Errno::ESRCH
      nil
    ensure
      Process.waitpid2(pid)
      raise Failed, "#{name} took over #{TIMEOUT.to_i} seconds"
    end
  end
end
