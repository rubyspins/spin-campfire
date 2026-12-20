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
    MAX_MEMORY = 1 << (RUBY_PLATFORM.include?("darwin") ? 62 : 30)
    SCALE = "scale=w='min(1200,iw)':h='min(800,ih)':force_original_aspect_ratio=decrease"
    # The demuxer for each type the upload sniffer names, so ffmpeg reads nothing else.
    DEMUXERS = {"video/mp4" => "mov", "video/quicktime" => "mov", "video/webm" => "matroska"}.freeze

    class Failed < StandardError; end

    # The still's blob, made at most once per blob, or nil.
    def make(blob)
      digest = Media.thumb_digest
      existing = Store::Files.find_variant_blob(blob.id, digest)
      return existing if on_disk?(existing)
      return nil unless Media.previewable?(blob.content_type) && on_disk?(blob)
      Store.make_directory(Store::Files.root)
      base = File.join(Store::Files.root, "tmp_#{SecureRandom.hex(8)}")
      begin
        store_still(blob, digest, still_from(blob, base))
      rescue Failed, Vips::Error, SystemCallError => e
        warn "Posted #{blob.filename.inspect} without a preview: #{e.message.lines.first.to_s.chomp}"
        nil
      ensure
        Store::Files.delete_file("#{base}.png")
        Store::Files.delete_file("#{base}.webp") # gone once stored
      end
    end

    private def on_disk?(blob)
      !blob.nil? && !blob.path.empty? && File.file?(blob.path)
    end

    # The first frame or page at base.png, shrunk into base.webp.
    private def still_from(blob, base)
      frame = "#{base}.png"
      if blob.content_type == "application/pdf"
        run("pdftoppm", spawn_pdftoppm(blob.path, base)) # it adds .png to the name it's given
      else
        run("ffmpeg", spawn_ffmpeg(blob.path, DEMUXERS.fetch(blob.content_type), frame))
      end
      shrink(frame, "#{base}.webp")
    end

    private def shrink(frame, target)
      raise Failed, "no still" unless File.file?(frame)
      raise Failed, "still over #{MAX_STILL_BYTES} bytes" if File.size(frame) > MAX_STILL_BYTES
      image = Vips::Image.new_from_file("#{frame}[fail-on=error]")
      raise Failed, "still of #{image.width}x#{image.height}" unless Media.dimensions_allowed?(image.width, image.height)
      thumb = image.thumbnail_image(1200, height: 800, size: :down)
      thumb.write_to_file(target)
      Still.new(target, thumb.width, thumb.height)
    end

    Still = Struct.new(:path, :width, :height)

    private def store_still(blob, digest, still)
      staged = Store::Files.stage_path(still.path, filename: Media.variant_filename(blob.filename, "webp"), content_type: "image/webp")
      meta = JSON.generate({"identified" => true, "analyzed" => true, "width" => still.width, "height" => still.height})
      made = Store::Files.store_variant(blob.id, digest, staged, meta)
      size(blob, made)
      made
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
        stop(name, pid) if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.02
      end
    end

    private def stop(name, pid)
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
        nil
      end
      Process.waitpid2(pid)
      raise Failed, "#{name} took over #{TIMEOUT.to_i} seconds"
    end
  end
end
