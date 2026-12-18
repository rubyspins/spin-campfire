# frozen_string_literal: true

require "json"
require "securerandom"
require "vips"
require_relative "media"
require_relative "store/files"

module Campfire
  # Stills of videos and PDFs, like Rails' previewers: ffmpeg's first frame of a video and
  # pdftoppm's first page of a PDF, kept as the attachment's thumbnail variant. Both are
  # optional. A missing program, a damaged file or one over the limits leaves the plain
  # link, and logs one line.
  module Preview
    extend self

    TIMEOUT = 10.0
    MAX_FRAME_PIXELS = 40_000_000 # an 8K frame fits
    MAX_STILL_BYTES = 16 * 1024 * 1024
    # macOS refuses an address-space limit below its default (EINVAL), so the limit holds
    # on Linux, where the image runs; a Mac keeps the CPU and wall-clock limits.
    MAX_MEMORY = RUBY_PLATFORM.include?("darwin") ? 1 << 62 : 1 << 30
    SCALE = "scale=w='min(1200,iw)':h='min(800,ih)':force_original_aspect_ratio=decrease"
    # The demuxer for each type the upload sniffer names, so ffmpeg reads nothing else.
    DEMUXERS = {"video/mp4" => "mov", "video/quicktime" => "mov", "video/webm" => "matroska"}.freeze

    class Failed < StandardError; end

    # The still's blob, made at most once per blob, or nil.
    def make(blob)
      digest = Media.thumb_digest
      existing = Store::Files.find_variant_blob(blob.id, digest)
      return existing if existing && !existing.path.empty? && File.file?(existing.path)
      return nil unless Media.previewable?(blob.content_type)
      return nil if blob.path.empty? || !File.file?(blob.path)

      Store.make_directory(Store::Files.root)
      base = File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}")
      frame = "#{base}.png"
      still = "#{base}.webp"
      begin
        if blob.content_type == "application/pdf"
          # pdftoppm adds .png to the name it's given.
          run("pdftoppm", spawn_pdftoppm(blob.path, base))
        else
          run("ffmpeg", spawn_ffmpeg(blob.path, DEMUXERS.fetch(blob.content_type), frame))
        end
        raise Failed, "no still" unless File.file?(frame)
        raise Failed, "still over #{MAX_STILL_BYTES} bytes" if File.size(frame) > MAX_STILL_BYTES
        image = Vips::Image.new_from_file("#{frame}[fail-on=error]")
        raise Failed, "still of #{image.width}x#{image.height}" unless Media.dimensions_allowed?(image.width, image.height)
        thumb = image.thumbnail_image(1200, height: 800, size: :down)
        thumb.write_to_file(still)
        meta = JSON.generate({"identified" => true, "analyzed" => true, "width" => thumb.width, "height" => thumb.height})
        staged = Store::Files.stage_path(still, filename: Media.variant_filename(blob.filename, "webp"), content_type: "image/webp")
        still = nil
        made = Store::Files.store_variant(blob.id, digest, staged, meta)
        size(blob, made)
        made
      rescue Failed, Vips::Error, SystemCallError => error
        warn "Posted #{blob.filename.inspect} without a preview: #{error.message.lines.first.to_s.chomp}"
        nil
      ensure
        Store::Files.delete_file(frame)
        Store::Files.delete_file(still) unless still.nil?
      end
    end

    # The box a message draws around the still, as Rails' analyzers give a video or a PDF.
    def size(blob, still)
      return if blob.metadata["width"].to_i > 0 && blob.metadata["height"].to_i > 0
      updated = blob.metadata.merge("width" => still.metadata["width"].to_i, "height" => still.metadata["height"].to_i)
      Store::Files.update_metadata(blob.id, JSON.generate(updated))
    end

    # Arguments as a list, never through a shell. Each child gets TIMEOUT seconds of CPU and
    # MAX_MEMORY of address space as well as the wall clock in #run.
    def spawn_ffmpeg(source, demuxer, target)
      Process.spawn("ffmpeg", "-nostdin", "-v", "error", "-threads", "1", "-filter_threads", "1",
        "-protocol_whitelist", "file", "-max_pixels", MAX_FRAME_PIXELS.to_s, "-f", demuxer, "-i", source,
        "-map", "0:v:0", "-frames:v", "1", "-an", "-sn", "-dn", "-vf", SCALE, "-f", "image2", "-c:v", "png", "-y", target,
        in: File::NULL, out: File::NULL, err: File::NULL, rlimit_cpu: TIMEOUT.to_i, rlimit_as: MAX_MEMORY)
    rescue SystemCallError
      raise Failed, "ffmpeg is not installed"
    end

    def spawn_pdftoppm(source, target)
      Process.spawn("pdftoppm", "-f", "1", "-l", "1", "-singlefile", "-cropbox", "-scale-to", "1200", "-png", source, target,
        in: File::NULL, out: File::NULL, err: File::NULL, rlimit_cpu: TIMEOUT.to_i, rlimit_as: MAX_MEMORY)
    rescue SystemCallError
      raise Failed, "pdftoppm is not installed"
    end

    # Waits for the child for at most TIMEOUT seconds, then kills it.
    def run(name, pid)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
      loop do
        done = Process.waitpid2(pid, Process::WNOHANG)
        unless done.nil?
          status = done[1]
          raise Failed, "#{name} failed" unless status.success?
          return
        end
        if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
          begin
            Process.kill("KILL", pid)
          rescue Errno::ESRCH
            nil
          end
          Process.waitpid2(pid)
          raise Failed, "#{name} took over #{TIMEOUT.to_i} seconds"
        end
        sleep 0.02
      end
    end
  end
end
