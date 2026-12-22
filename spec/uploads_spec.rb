require "digest"
require "fileutils"
require "json"
require "securerandom"
require "socket"
require "tmpdir"
require "vips"
require "zlib"
require "spec_helper"
require_relative "support/big_file_app"

module UploadsHelpers
  def get_binary(path, as: nil, **headers)
    req = Net::HTTP::Get.new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    expect(res.code).not_to(eq("500"), "GET #{path}\n#{Server.log.lines.last(10).join}")
    res
  end

  def upload_file(path, data, filename:, content_type:, as: nil, fields: {}, name: "message[attachment]", port: Server.port)
    boundary = "----CampfireTest#{SecureRandom.hex(8)}"
    body = +"".b
    fields.each do |name, value|
      body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{name}\"\r\n\r\n#{value}\r\n".b
    end
    body << "--#{boundary}\r\nContent-Disposition: form-data; name=\"#{name}\"; filename=\"#{filename}\"\r\n" \
            "Content-Type: #{content_type}\r\n\r\n".b
    body << data.b
    body << "\r\n--#{boundary}--\r\n".b

    req = Net::HTTP::Post.new(path)
    req["cookie"] = as if as
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = body
    res = Net::HTTP.start("127.0.0.1", port) { |http| http.request(req) }
    res.body&.force_encoding(Encoding::UTF_8)
    expect(res.code).not_to(eq("500"), "POST #{path}\n#{Server.log.lines.last(10).join}")
    res
  end

  # Stored lying down, with the camera's note to turn it upright.
  def make_portrait_photo(width, height)
    turned = Vips::Image.black(height, width, bands: 3).cast(:uchar).copy(interpretation: :srgb)
    turned.mutate { |image| image.set_type!(GObject::GINT_TYPE, "orientation", 6) }.write_to_buffer(".jpg").b
  end

  def make_image(width, height, ext)
    Vips::Image.black(width, height).add(128).cast(:uchar).write_to_buffer(ext).b
  end

  def png_chunk(type, data)
    crc = Zlib.crc32(type + data)
    [data.bytesize].pack("N") + type + data + [crc].pack("N")
  end

  # Minimal syntactically valid PNG whose IHDR declares arbitrary width x height.
  def make_png_with_dimensions(width, height)
    ihdr = [width, height, 8, 0, 0, 0, 0].pack("NNCCCCC")
    idat = Zlib::Deflate.deflate("\x00".b)
    "\x89PNG\r\n\x1A\n".b + png_chunk("IHDR".b, ihdr) + png_chunk("IDAT".b, idat) + png_chunk("IEND".b, "".b)
  end

  # Valid PNG header with corrupted compressed pixel stream.
  def make_corrupt_body_png(width, height)
    ihdr = [width, height, 8, 0, 0, 0, 0].pack("NNCCCCC")
    "\x89PNG\r\n\x1A\n".b + png_chunk("IHDR".b, ihdr) + png_chunk("IDAT".b, "corrupt-zlib-bytes".b) + png_chunk("IEND".b, "".b)
  end

  def seed_attachment(record_type, record_id, name, bytes, filename:, content_type:)
    key = SecureRandom.hex(14)
    path = File.join(Server.storage_dir, key[0, 2], key[2, 2], key)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, bytes.b)
    blob_id = Server.db[:active_storage_blobs].insert(key: key, filename: filename, content_type: content_type, metadata: "{}", service_name: "local", byte_size: bytes.bytesize, checksum: Digest::MD5.base64digest(bytes.b), created_at: Server::NOW)
    Server.db[:active_storage_attachments].insert(name: name, record_type: record_type, record_id: record_id, blob_id: blob_id, created_at: Server::NOW)
  end

  def blob_of(attachment_id)
    Server.db[:active_storage_blobs].where(id: Server.db[:active_storage_attachments].where(id: attachment_id).select(:blob_id)).first
  end

  def storage_files
    return [] unless Dir.exist?(Server.storage_dir)

    Dir.glob("#{Server.storage_dir}/**/*").select { |p| File.file?(p) }.sort
  end

  def blob_count = Server.db[:active_storage_blobs].count
end

include UploadsHelpers

describe "Uploads" do
  let(:ada) { sign_in("ada") }
  let(:eve) { sign_in("eve") }

  context "pictures" do
    it "can come with joining" do
      picture = make_image(400, 300, ".png") + "\0" * 200_000
      [["photo.png", picture, 1], ["page.html", "<html></html>", 0]].each do |filename, data, kept|
        email = "#{filename}@example.test"
        res = upload_file("/join/#{Server::JOIN_CODE}", data, filename: filename, content_type: "image/png", name: "user[avatar]",
          fields: {"user[name]" => "Pat", "user[email_address]" => email, "user[password]" => Server::PASSWORD})
        expect(res.code).to eq("303")
        count = Server.db[:active_storage_attachments].where(record_type: "User", name: "avatar", record_id: Server.db[:users].where(email_address: email).select(:id)).count
        expect(count).to eq(kept)
        page = get("/users/me/sidebar", as: res["set-cookie"].split(";").first).body
        avatar = get_binary(page[/<img src="([^"]+)"[^>]*view-transition-name: avatar-/, 1], as: ada)
        expect(avatar["content-type"]).to eq(kept == 1 ? "image/webp" : "image/svg+xml")
      end
    end

    it "keep a portrait photo's shape" do
      res = upload_file("/rooms/1/messages", make_portrait_photo(600, 900), filename: "phone.jpg", content_type: "image/jpeg", as: ada)
      id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
      thumb = Vips::Image.new_from_buffer(get_binary("/attachments/#{id}?variant=thumb", as: ada).body.b, "")
      metadata = JSON.parse(blob_of(id)["metadata"])
      expect([[thumb.width, thumb.height], metadata.values_at("width", "height")]).to eq([[533, 800], [600, 900]])
    end

    # Serves the block with a picture attached, then takes it away again.
    def with_picture(type, id, name)
      attachment = seed_attachment(type, id, name, make_image(800, 600, ".png"), filename: "#{name}.png", content_type: "image/png")
      yield
    ensure
      Server.db[:active_storage_attachments].where(id: attachment).delete
    end

    def size_of(res)
      image = Vips::Image.new_from_buffer(res.body.b, "")
      [res.code, res["content-type"], image.width, image.height]
    end

    it "show an avatar as a small WebP, or the person's initials" do
      link = get("/rooms/1", as: ada).body[%r{/users/[^"/]+--\h+/avatar}]
      # A new picture gets a new address (?v=). The old one may be answered for a second more.
      with_picture("User", 1, "avatar") { expect(size_of(get_binary("#{link}?v=1", as: ada))).to eq(["200", "image/webp", 512, 384]) }

      initials = get("#{link}?v=2", as: ada)
      expect([initials.code, initials["content-type"]]).to eq(["200", "image/svg+xml"])
      expect(initials.body).to include(">A</text>")
    end

    it "show the account's logo in two sizes, or Campfire's" do
      with_picture("Account", Server.db[:accounts].get(:id), "logo") do
        expect(size_of(get_binary("/account/logo"))).to eq(["200", "image/png", 512, 384])
        expect(size_of(get_binary("/account/logo?size=small"))).to eq(["200", "image/png", 192, 144])
      end
      default = get_binary("/account/logo")
      expect([default.code, default["content-type"]]).to eq(["200", "image/png"])
    end
  end

  context "attachments" do
    context "that are images" do
      let(:png) { make_image(1600, 1000, ".png") }
      let!(:posted) { upload_file("/rooms/1/messages", png, filename: "photo.png", content_type: "image/png", as: ada) }
      let(:id) { posted.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i }

      it "are stored as Active Storage stores them" do
        expect(posted.code).to(eq("200"), posted.body)
        expect(posted["content-type"]).to match(%r{\Atext/vnd\.turbo-stream\.html})
        expect(posted.body).to include(%(href="/attachments/#{id}?inline=1"))
        key, type, size = blob_of(id).values_at("key", "content_type", "byte_size")
        expect([type, size]).to eq(["image/png", png.bytesize])
        expect(File.file?(File.join(Server.storage_dir, key[0, 2], key[2, 2], key))).to be_truthy
      end

      it "open in the page or download" do
        {"?inline=1" => /\Ainline;/, "" => /\Aattachment;.*photo\.png/}.each do |query, disposition|
          res = get_binary("/attachments/#{id}#{query}", as: ada)
          expect([res.code, res["content-type"], res["x-content-type-options"]]).to eq(["200", "image/png", "nosniff"])
          expect(res["content-disposition"]).to match(disposition)
          expect(res.body.b).to eq(png)
        end
      end

      it "get a thumbnail that is sent once" do
        thumb = get_binary("/attachments/#{id}?variant=thumb", as: ada)
        expect([thumb.code, thumb["content-type"], thumb["x-content-type-options"]]).to eq(["200", "image/webp", "nosniff"])
        image = Vips::Image.new_from_buffer(thumb.body.b, "")
        expect([image.width, image.height]).to eq([1200, 750])
        expect(get_binary("/attachments/#{id}?variant=thumb", as: ada, if_none_match: thumb["etag"]).code).to eq("304")
      end
    end

    it "get their type from their bytes, and unsafe types download" do
      # PNG bytes disguised with an .html extension and text/html header are detected as PNG.
      png = make_image(80, 60, ".png")
      res = upload_file("/rooms/2/messages", png, filename: "fake.html", content_type: "text/html", as: ada)
      expect(res.code).to eq("200")
      png_att = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
      expect(png_att).to(be > 0)
      expect(get_binary("/attachments/#{png_att}?inline=1", as: ada)["content-type"]).to eq("image/png")

      # SVG and HTML bytes disguised with image extensions/headers are never served inline.
      [
        ["evil.png", "image/png", %(<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"></svg>)],
        ["page.jpg", "image/jpeg", "<!DOCTYPE html><html><script>alert(1)</script></html>"],
        ["notes.bin", "application/x-unknown", "plain unknown content"]
      ].each do |filename, claimed_type, payload|
        uploaded = upload_file("/rooms/2/messages", payload, filename: filename, content_type: claimed_type, as: ada)
        expect(uploaded.code).to(eq("200"), filename)
        att_id = uploaded.body[%r{href="/attachments/(\d+)"}, 1].to_i
        expect(att_id).to(be > 0, uploaded.body)
        expect(uploaded.body).not_to(include("?variant=thumb"), filename)

        dl = get_binary("/attachments/#{att_id}?inline=1", as: ada)
        expect(dl.code).to(eq("200"), filename)
        expect(dl["content-type"]).to(eq("application/octet-stream"), filename)
        expect(dl["x-content-type-options"]).to(eq("nosniff"), filename)
        expect(dl["content-disposition"]).to(match(/\Aattachment;/), filename)
        expect(dl.body.b).to(eq(payload.b), filename)
        expect(get_binary("/attachments/#{att_id}?variant=thumb", as: ada).code).to(eq("404"), filename)
      end

      # Even a Rails-seeded blob whose DB row claims image/svg+xml is forced to download.
      msg_id = Server.insert(:messages, room_id: 2, creator_id: 1, client_message_id: "seeded-svg-#{SecureRandom.hex(4)}")
      seeded_att = seed_attachment("Message", msg_id, "attachment", "<svg onload='x()'></svg>", filename: "seeded.svg", content_type: "image/svg+xml")
      seeded = get_binary("/attachments/#{seeded_att}?inline=1", as: ada)
      expect(seeded.code).to eq("200")
      expect(seeded["content-type"]).to eq("application/octet-stream")
      expect(seeded["x-content-type-options"]).to eq("nosniff")
      expect(seeded["content-disposition"]).to match(/\Aattachment;/)
    end

    it "leave no files when too large" do
      before_files = storage_files
      before_blobs = blob_count

      # Exceeds MAX_FILE_BYTES (25 MiB) while still inside MAX_BODY_BYTES (26 MiB).
      res = upload_file("/rooms/2/messages", "a" * (25 * 1024 * 1024 + 1024), filename: "big.bin", content_type: "application/octet-stream", as: ada)
      expect(res.code).to eq("413")
      expect(blob_count).to eq(before_blobs)
      expect(storage_files).to eq(before_files)

      # Exceeds route max_body (26 MiB) and is rejected immediately from Content-Length.
      raw = TCPSocket.open("127.0.0.1", Server.port) do |sock|
        sock.write("POST /rooms/2/messages HTTP/1.1\r\nHost: 127.0.0.1:#{Server.port}\r\nCookie: #{ada}\r\n" \
                   "Content-Type: multipart/form-data; boundary=x\r\nContent-Length: #{26 * 1024 * 1024 + 4096}\r\nConnection: close\r\n\r\n")
        sock.read
      end
      expect(raw).to match(%r{\AHTTP/1\.1 413\b})
      expect(blob_count).to eq(before_blobs)
      expect(storage_files).to eq(before_files)
    end

    it "download without a thumbnail when their dimensions are too large" do
      huge_png = make_png_with_dimensions(20_000, 20_000)
      res = upload_file("/rooms/2/messages", huge_png, filename: "bomb.png", content_type: "image/png", as: ada)
      expect(res.code).to(eq("200"), res.body)
      att_id = res.body[%r{href="/attachments/(\d+)"}, 1].to_i
      expect(att_id).to(be > 0)
      expect(res.body).not_to include("?variant=thumb")

      expect(get_binary("/attachments/#{att_id}?variant=thumb", as: ada).code).to eq("404")
      dl = get_binary("/attachments/#{att_id}", as: ada)
      expect(dl.code).to eq("200")
      expect(dl.body.b).to eq(huge_png)
    end

    it "download without a thumbnail when damaged" do
      [
        ["corrupt-header.png", "\x89PNG\r\n\x1A\n".b + ("not a real png" * 16).b],
        ["corrupt-body.png", make_corrupt_body_png(64, 64)]
      ].each do |filename, bytes|
        res = upload_file("/rooms/2/messages", bytes, filename: filename, content_type: "image/png", as: ada)
        expect(res.code).to(eq("200"), filename)
        att_id = res.body[%r{href="/attachments/(\d+)"}, 1].to_i
        expect(att_id).to(be > 0, res.body)
        expect(res.body).not_to(include("?variant=thumb"), filename)
        expect(get_binary("/attachments/#{att_id}?variant=thumb", as: ada).code).to(eq("404"), filename)

        dl = get_binary("/attachments/#{att_id}", as: ada)
        expect(dl.code).to(eq("200"), filename)
        expect(dl.body.b).to(eq(bytes), filename)
      end
    end

    it "are only for members of the room" do
      res = upload_file("/rooms/1/messages", make_image(64, 64, ".png"), filename: "secret.png", content_type: "image/png", as: ada)
      id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
      ["", "?inline=1", "?variant=thumb"].each { |query| expect(get_binary("/attachments/#{id}#{query}", as: eve).code).to(eq("404"), query) }
      expect(get_binary("/attachments/#{id}").code).to eq("302")
    end

    it "leave nothing behind when they are refused" do
      before = storage_files
      png = make_image(64, 64, ".png")
      expect(upload_file("/rooms/1/messages", png, filename: "denied.png", content_type: "image/png", as: eve).code).to eq("404")
      expect(upload_file("/rooms/2/messages", png, filename: "bad-id.png", content_type: "image/png",
        fields: {"message[client_message_id]" => "x" * 200}, as: ada).code).to eq("422")
      expect(storage_files).to eq(before)
    end

    it "are stored once when a post is retried" do
      fields = {"message[client_message_id]" => "upload-retry-#{SecureRandom.hex(6)}"}
      first, second = Array.new(2) do
        res = upload_file("/rooms/2/messages", make_image(64, 64, ".png"), filename: "once.png", content_type: "image/png", fields: fields, as: ada)
        expect(res.code).to eq("200")
        [res.body[/id="message_(\d+)"/, 1], storage_files]
      end
      expect(second).to eq(first)
    end

    it "go with their message and room" do
      png = make_image(120, 90, ".png")
      before_files = storage_files
      res = upload_file("/rooms/2/messages", png, filename: "temp.png", content_type: "image/png", as: ada)
      msg_id = res.body[/id="message_(\d+)"/, 1].to_i
      att_id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
      created_files = storage_files - before_files
      expect(created_files.length).to(eq(2), "expected original and thumbnail files on disk")

      expect(delete("/messages/#{msg_id}", as: ada).code).to eq("200")
      expect(get_binary("/attachments/#{att_id}", as: ada).code).to eq("404")
      expect(storage_files).to eq(before_files)

      # Room deletion purges every attachment and variant in that room.
      room = post("/rooms/closeds", {"room[name]" => "Temp files"}, as: ada)["location"][/\d+/].to_i
      before_room_files = storage_files
      2.times { |i| expect(upload_file("/rooms/#{room}/messages", png, filename: "f#{i}.png", content_type: "image/png", as: ada).code).to eq("200") }
      expect((storage_files - before_room_files).length).to eq(4)
      expect(delete("/rooms/#{room}", as: ada).code).to eq("303")
      expect(storage_files).to eq(before_room_files)
    end

    # Growth, not the total: a worker starts at 43 MB on Linux. Natively it grows 25 to 36 MB
    # (more on macOS), far below the file. CRuby's malloc keeps freed chunk buffers after the upload.
    it "stream 100 MB each way with flat memory" do
      app = BigFileApp.new(ada_digest: Server.db[:users].where(id: 1).get(:password_digest))
      app.warm_up { |cookie| upload_file("/rooms/1/messages", "x" * 1024 * 1024, filename: "warm.bin", content_type: "application/octet-stream", as: cookie, port: app.port) }

      start = app.rss_mb
      peak = app.peak_mb_during do
        id = app.upload
        uploaded = app.rss_mb
        expect(app.download(id)).to eq([BigFileApp::SIZE, app.sha])
        expect(app.rss_mb - uploaded).to be < 15.0
      end
      expect(peak - start).to be < (ENV.fetch("CAMPFIRE_RUNTIME", "cruby") == "native" ? 50.0 : 160.0)
    ensure
      app&.stop
    end
  end
end
