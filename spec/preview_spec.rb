require "fileutils"
require "json"
require "securerandom"
require "tmpdir"
require "spec_helper"

# Stills of videos and PDFs, made by ffmpeg and pdftoppm in the jobs process.
module PreviewHelpers
  # An MP4 of a test pattern, from the ffmpeg on this machine.
  def video(width, height)
    Dir.mktmpdir do |dir|
      out = File.join(dir, "v.mp4")
      system("ffmpeg", "-v", "error", "-f", "lavfi", "-i", "testsrc=size=#{width}x#{height}:rate=5", "-t", "0.6",
        "-c:v", "mpeg4", "-y", out, exception: true)
      File.binread(out)
    end
  end

  # A one-page PDF of the given size in points, half of it blue.
  def pdf(width, height)
    content = "0.2 0.4 0.8 rg 0 0 #{width / 2} #{height / 2} re f"
    objects = ["<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
               "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 #{width} #{height}] /Contents 4 0 R >>",
               "<< /Length #{content.bytesize} >>\nstream\n#{content}\nendstream"]
    out = +"%PDF-1.4\n"
    offsets = objects.each_with_index.map do |body, i|
      offset = out.bytesize
      out << "#{i + 1} 0 obj\n#{body}\nendobj\n"
      offset
    end
    xref = out.bytesize
    out << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n"
    offsets.each { |offset| out << format("%010d 00000 n \n", offset) }
    out << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
  end

  # Posts a file to the lobby; its attachment id and blob id.
  def attach(data, filename, content_type)
    boundary = "----PreviewTest#{SecureRandom.hex(8)}"
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"#{filename}\"\r\n".b +
           "Content-Type: #{content_type}\r\n\r\n".b + data.b + "\r\n--#{boundary}--\r\n".b
    req = Net::HTTP::Post.new("/rooms/#{LOBBY}/messages")
    req["cookie"] = ada
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = body
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    expect(res.code).to(eq("200"), res.body)
    id = res.body[%r{/attachments/(\d+)}, 1].to_i
    expect(id).to(be > 0, res.body)
    [id, Server.db[:active_storage_attachments].where(id: id).get(:blob_id)]
  end

  def binary(path)
    req = Net::HTTP::Get.new(path)
    req["cookie"] = ada
    Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
  end

  def stills(blob) = Server.db[:active_storage_variant_records].where(blob_id: blob).count

  # The still's blob id: the one attached to the blob's variant record.
  def variant_blob(blob)
    Server.db[:active_storage_variant_records].join(:active_storage_attachments, record_id: :id)
      .where(active_storage_variant_records: {blob_id: blob}, active_storage_attachments: {record_type: "ActiveStorage::VariantRecord"})
      .get(active_storage_attachments: :blob_id)
  end

  def wait_for_still(blob)
    wait_until(20) { stills(blob) == 1 && variant_blob(blob) }
    variant_blob(blob)
  end

  def wait_for_job(key)
    state = nil
    wait_until(20) { %w[done failed].include?(state = Server.db[:spin_jobs].where(key: key).get(:state)) }
    state
  end

  def metadata(blob) = JSON.parse(Server.db[:active_storage_blobs].where(id: blob).get(:metadata).to_s)

  def wait_until(seconds = 20)
    deadline = Time.now + seconds
    sleep 0.1 until yield || Time.now > deadline
    expect(yield).to(be_truthy, "timed out")
  end

  # PATH with every program but one: the folders that hold it come back as links to the rest.
  def path_without(program)
    links = Dir.mktmpdir("path")
    dirs = ENV.fetch("PATH").split(":").uniq.select { |dir| File.directory?(dir) }
    dirs.filter_map do |dir|
      next dir unless File.exist?(File.join(dir, program))

      Dir.children(dir).each do |name|
        next if name == program || File.exist?(File.join(links, name))

        File.symlink(File.join(dir, name), File.join(links, name))
      end
      nil
    end.push(links).join(":")
  end
end

include PreviewHelpers

describe "Previews" do
  let(:ada) { sign_in("ada") }

  it "shows a video's first frame" do
    id, blob = attach(video(640, 360), "clip.mp4", "video/mp4")
    still = wait_for_still(blob)
    thumb = binary("/attachments/#{id}?variant=thumb")
    expect([thumb.code, thumb["content-type"]]).to eq(["200", "image/webp"])
    expect(metadata(still).values_at("width", "height")).to eq([640, 360])
    expect(metadata(blob).values_at("width", "height")).to eq([640, 360])
    page = get("/rooms/#{LOBBY}", as: ada).body
    expect(page).to match(%r{<video src="/attachments/#{id}\?inline=1" poster="/attachments/#{id}\?variant=thumb"})
    expect(page).to include("aspect-ratio: 640 / 360;")
  end

  it "shows a PDF's first page" do
    id, blob = attach(pdf(612, 792), "letter.pdf", "application/pdf")
    still = wait_for_still(blob)
    width, height = metadata(still).values_at("width", "height")
    expect(height).to eq(800)
    expect(width).to be_within(2).of(618)
    page = get("/rooms/#{LOBBY}", as: ada).body
    expect(page).to match(%r{<a href="/attachments/#{id}\?inline=1" class="flex" target="_blank" rel="noopener"><img src="/attachments/#{id}\?variant=thumb"})
  end

  it "makes a small still of a huge PDF page" do
    _, blob = attach(pdf(20_000, 20_000), "poster.pdf", "application/pdf")
    width, height = metadata(wait_for_still(blob)).values_at("width", "height")
    expect([width, height].max).to(be <= 1200)
  end

  it "leaves a damaged video without a still" do
    id, blob = attach(video(320, 240)[0, 2000], "broken.mp4", "video/mp4")
    expect(wait_for_job("preview-#{blob}")).to eq("done")
    expect(stills(blob)).to eq(0)
    expect(Server.log.scan(%(Posted "broken.mp4" without a preview)).size).to(eq(1), Server.log.lines.last(5).join)
    page = get("/rooms/#{LOBBY}", as: ada).body
    expect(page).to match(%r{<video src="/attachments/#{id}\?inline=1" controls})
  end

  it "makes nothing new when a second job runs for the same file" do
    _, blob = attach(video(320, 240), "twice.mp4", "video/mp4")
    still = wait_for_still(blob)
    now = (Time.now.to_f * 1000).to_i
    Server.db[:spin_jobs].insert(key: "again-#{blob}", handler: "preview", payload: blob.to_s, payload_version: 1, state: "pending", run_at: now, max_attempts: 3, created_at: now, updated_at: now)
    expect(wait_for_job("again-#{blob}")).to eq("done")
    expect([stills(blob), variant_blob(blob)]).to eq([1, still])
  end

  it "plays audio in place" do
    id, = attach("ID3".b + Random.new(1).bytes(500), "song.mp3", "audio/mpeg")
    expect(get("/rooms/#{LOBBY}", as: ada).body).to match(%r{<audio src="/attachments/#{id}\?inline=1" controls preload="none"></audio>})
  end

  it "leaves a video without a still when ffmpeg is missing" do
    app = Server::Fresh.new("PATH" => path_without("ffmpeg"))
    db = app.db
    at = Server::NOW
    db[:users].insert(id: 1, name: "Ada", created_at: at, updated_at: at)
    db[:rooms].insert(id: 1, name: "Lobby", type: "Rooms::Open", creator_id: 1, created_at: at, updated_at: at)
    db[:messages].insert(id: 1, room_id: 1, creator_id: 1, client_message_id: "clip", created_at: at, updated_at: at)
    data = video(320, 240)
    key = SecureRandom.hex(14)
    FileUtils.mkdir_p(File.join(app.storage_dir, key[0, 2], key[2, 2]))
    File.binwrite(File.join(app.storage_dir, key[0, 2], key[2, 2], key), data)
    db[:active_storage_blobs].insert(id: 1, key: key, filename: "clip.mp4", content_type: "video/mp4", metadata: "{}", service_name: "local", byte_size: data.bytesize, checksum: "", created_at: at)
    db[:active_storage_attachments].insert(name: "attachment", record_type: "Message", record_id: 1, blob_id: 1, created_at: at)
    now = (Time.now.to_f * 1000).to_i
    db[:spin_jobs].insert(key: "preview-1", handler: "preview", payload: "1", payload_version: 1, state: "pending", run_at: now, max_attempts: 3, created_at: now, updated_at: now)
    app.start
    state = nil
    wait_until { %w[done failed].include?(state = db[:spin_jobs].where(key: "preview-1").get(:state)) }
    expect(state).to eq("done")
    expect(db[:active_storage_variant_records].count).to eq(0)
    expect(app.log).to include(%(Posted "clip.mp4" without a preview: ffmpeg is not installed))
  ensure
    app&.stop
  end
end
