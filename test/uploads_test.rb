# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "securerandom"
require "socket"
require "tmpdir"
require "vips"
require "zlib"
require "test_helper"

class UploadsTest < CampfireTest
  def setup
    @ada = sign_in("ada")
    @eve = sign_in("eve")
  end

  def test_joining_with_a_picture
    picture = make_image(400, 300, ".png") + "\0" * 200_000
    [["photo.png", picture, 1], ["page.html", "<html></html>", 0]].each do |filename, data, kept|
      email = "#{filename}@example.test"
      res = upload_file("/join/#{Server::JOIN_CODE}", data, filename: filename, content_type: "image/png", name: "user[avatar]",
        fields: {"user[name]" => "Pat", "user[email_address]" => email, "user[password]" => Server::PASSWORD})
      assert_equal "303", res.code
      count = Server.db.execute("SELECT COUNT(*) FROM active_storage_attachments a JOIN users u ON u.id = a.record_id " \
        "WHERE a.record_type = 'User' AND a.name = 'avatar' AND u.email_address = ?", [email]).flatten.first
      assert_equal kept, count
      page = get("/users/me/sidebar", as: res["set-cookie"].split(";").first).body
      avatar = get_binary(page[/<img src="([^"]+)"[^>]*view-transition-name: avatar-/, 1], as: @ada)
      assert_equal kept == 1 ? "image/webp" : "image/svg+xml", avatar["content-type"]
    end
  end

  def test_a_portrait_photo_keeps_its_shape
    res = upload_file("/rooms/1/messages", make_portrait_photo(600, 900), filename: "phone.jpg", content_type: "image/jpeg", as: @ada)
    id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
    thumb = Vips::Image.new_from_buffer(get_binary("/attachments/#{id}?variant=thumb", as: @ada).body.b, "")
    metadata = JSON.parse(Server.db.execute("SELECT b.metadata FROM active_storage_attachments a " \
      "JOIN active_storage_blobs b ON b.id = a.blob_id WHERE a.id = ?", [id]).flatten.first)
    assert_equal [[533, 800], [600, 900]], [[thumb.width, thumb.height], metadata.values_at("width", "height")]
  end

  def test_image_upload_stores_active_storage_layout_and_serves_thumbnail_and_original
    png = make_image(1600, 1000, ".png")
    res = upload_file("/rooms/1/messages", png, filename: "photo.png", content_type: "image/png", as: @ada)
    assert_equal "200", res.code, res.body
    assert_match %r{\Atext/vnd\.turbo-stream\.html}, res["content-type"]

    att_id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
    assert_operator att_id, :>, 0, res.body
    assert_includes res.body, %(href="/attachments/#{att_id}?inline=1")

    key, ct, size = Server.db.execute(
      "SELECT b.key, b.content_type, b.byte_size FROM active_storage_attachments a " \
      "JOIN active_storage_blobs b ON b.id = a.blob_id WHERE a.id = ?", [att_id]
    ).first
    assert_equal ["image/png", png.bytesize], [ct, size]
    disk_path = File.join(Server.storage_dir, key[0, 2], key[2, 2], key)
    assert File.file?(disk_path), "expected Active Storage file at #{disk_path}"

    inline = get_binary("/attachments/#{att_id}?inline=1", as: @ada)
    assert_equal "200", inline.code
    assert_equal "image/png", inline["content-type"]
    assert_equal "nosniff", inline["x-content-type-options"]
    assert_match(/\Ainline;/, inline["content-disposition"])
    assert_equal png, inline.body.b

    download = get_binary("/attachments/#{att_id}", as: @ada)
    assert_equal "200", download.code
    assert_equal "nosniff", download["x-content-type-options"]
    assert_match(/\Aattachment;.*photo\.png/, download["content-disposition"])
    assert_equal png, download.body.b

    thumb = get_binary("/attachments/#{att_id}?variant=thumb", as: @ada)
    assert_equal "200", thumb.code
    assert_equal "image/webp", thumb["content-type"]
    assert_equal "nosniff", thumb["x-content-type-options"]
    thumb_img = Vips::Image.new_from_buffer(thumb.body.b, "")
    assert_equal [1200, 750], [thumb_img.width, thumb_img.height]

    cached = get_binary("/attachments/#{att_id}?variant=thumb", as: @ada, if_none_match: thumb["etag"])
    assert_equal "304", cached.code
  end

  def test_detects_content_type_from_magic_bytes_and_forces_unsafe_types_to_download
    # PNG bytes disguised with an .html extension and text/html header are detected as PNG.
    png = make_image(80, 60, ".png")
    res = upload_file("/rooms/2/messages", png, filename: "fake.html", content_type: "text/html", as: @ada)
    assert_equal "200", res.code
    png_att = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
    assert_operator png_att, :>, 0
    assert_equal "image/png", get_binary("/attachments/#{png_att}?inline=1", as: @ada)["content-type"]

    # SVG and HTML bytes disguised with image extensions/headers are never served inline.
    [
      ["evil.png", "image/png", %(<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"></svg>)],
      ["page.jpg", "image/jpeg", "<!DOCTYPE html><html><script>alert(1)</script></html>"],
      ["notes.bin", "application/x-unknown", "plain unknown content"]
    ].each do |filename, claimed_type, payload|
      uploaded = upload_file("/rooms/2/messages", payload, filename: filename, content_type: claimed_type, as: @ada)
      assert_equal "200", uploaded.code, filename
      att_id = uploaded.body[%r{href="/attachments/(\d+)"}, 1].to_i
      assert_operator att_id, :>, 0, uploaded.body
      refute_includes uploaded.body, "?variant=thumb", filename

      dl = get_binary("/attachments/#{att_id}?inline=1", as: @ada)
      assert_equal "200", dl.code, filename
      assert_equal "application/octet-stream", dl["content-type"], filename
      assert_equal "nosniff", dl["x-content-type-options"], filename
      assert_match(/\Aattachment;/, dl["content-disposition"], filename)
      assert_equal payload.b, dl.body.b, filename
      assert_equal "404", get_binary("/attachments/#{att_id}?variant=thumb", as: @ada).code, filename
    end

    # Even a Rails-seeded blob whose DB row claims image/svg+xml is forced to download.
    msg_id = Server.insert(:messages, room_id: 2, creator_id: 1, client_message_id: "seeded-svg-#{SecureRandom.hex(4)}")
    seeded_att = seed_attachment("Message", msg_id, "attachment", "<svg onload='x()'></svg>", filename: "seeded.svg", content_type: "image/svg+xml")
    seeded = get_binary("/attachments/#{seeded_att}?inline=1", as: @ada)
    assert_equal "200", seeded.code
    assert_equal "application/octet-stream", seeded["content-type"]
    assert_equal "nosniff", seeded["x-content-type-options"]
    assert_match(/\Aattachment;/, seeded["content-disposition"])
  end

  def test_oversized_upload_is_refused_without_leaving_files_on_disk
    before_files = storage_files
    before_blobs = blob_count

    # Exceeds MAX_FILE_BYTES (25 MiB) while still inside MAX_BODY_BYTES (26 MiB).
    res = upload_file("/rooms/2/messages", "a" * (25 * 1024 * 1024 + 1024), filename: "big.bin", content_type: "application/octet-stream", as: @ada)
    assert_equal "413", res.code
    assert_equal before_blobs, blob_count
    assert_equal before_files, storage_files

    # Exceeds route max_body (26 MiB) and is rejected immediately from Content-Length.
    raw = TCPSocket.open("127.0.0.1", Server.port) do |sock|
      sock.write("POST /rooms/2/messages HTTP/1.1\r\nHost: 127.0.0.1:#{Server.port}\r\nCookie: #{@ada}\r\n" \
                 "Content-Type: multipart/form-data; boundary=x\r\nContent-Length: #{26 * 1024 * 1024 + 4096}\r\nConnection: close\r\n\r\n")
      sock.read
    end
    assert_match(%r{\AHTTP/1\.1 413\b}, raw)
    assert_equal before_blobs, blob_count
    assert_equal before_files, storage_files
  end

  def test_oversized_image_dimensions_stay_downloadable_without_thumbnail
    huge_png = make_png_with_dimensions(20_000, 20_000)
    res = upload_file("/rooms/2/messages", huge_png, filename: "bomb.png", content_type: "image/png", as: @ada)
    assert_equal "200", res.code, res.body
    att_id = res.body[%r{href="/attachments/(\d+)"}, 1].to_i
    assert_operator att_id, :>, 0
    refute_includes res.body, "?variant=thumb"

    assert_equal "404", get_binary("/attachments/#{att_id}?variant=thumb", as: @ada).code
    dl = get_binary("/attachments/#{att_id}", as: @ada)
    assert_equal "200", dl.code
    assert_equal huge_png, dl.body.b
  end

  def test_damaged_images_stay_downloadable_without_thumbnail
    [
      ["corrupt-header.png", "\x89PNG\r\n\x1A\n".b + ("not a real png" * 16).b],
      ["corrupt-body.png", make_corrupt_body_png(64, 64)]
    ].each do |filename, bytes|
      res = upload_file("/rooms/2/messages", bytes, filename: filename, content_type: "image/png", as: @ada)
      assert_equal "200", res.code, filename
      att_id = res.body[%r{href="/attachments/(\d+)"}, 1].to_i
      assert_operator att_id, :>, 0, res.body
      refute_includes res.body, "?variant=thumb", filename
      assert_equal "404", get_binary("/attachments/#{att_id}?variant=thumb", as: @ada).code, filename

      dl = get_binary("/attachments/#{att_id}", as: @ada)
      assert_equal "200", dl.code, filename
      assert_equal bytes, dl.body.b, filename
    end
  end

  def test_attachments_require_room_membership_and_failed_uploads_leave_no_orphans
    png = make_image(64, 64, ".png")
    res = upload_file("/rooms/1/messages", png, filename: "secret.png", content_type: "image/png", as: @ada)
    assert_equal "200", res.code
    att_id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i

    assert_equal "404", get_binary("/attachments/#{att_id}", as: @eve).code
    assert_equal "404", get_binary("/attachments/#{att_id}?inline=1", as: @eve).code
    assert_equal "404", get_binary("/attachments/#{att_id}?variant=thumb", as: @eve).code
    assert_equal "302", get_binary("/attachments/#{att_id}").code

    # Failed uploads (non-member room, invalid client_message_id) and retries leave no extra files.
    before = storage_files
    assert_equal "404", upload_file("/rooms/1/messages", png, filename: "denied.png", content_type: "image/png", as: @eve).code
    assert_equal before, storage_files

    assert_equal "422", upload_file("/rooms/2/messages", png, filename: "bad-id.png", content_type: "image/png",
      fields: {"message[client_message_id]" => "x" * 200}, as: @ada).code
    assert_equal before, storage_files

    cid = "upload-retry-#{SecureRandom.hex(6)}"
    first = upload_file("/rooms/2/messages", png, filename: "once.png", content_type: "image/png",
      fields: {"message[client_message_id]" => cid}, as: @ada)
    assert_equal "200", first.code
    after_first = storage_files
    second = upload_file("/rooms/2/messages", png, filename: "once.png", content_type: "image/png",
      fields: {"message[client_message_id]" => cid}, as: @ada)
    assert_equal "200", second.code
    assert_equal first.body[/id="message_(\d+)"/, 1], second.body[/id="message_(\d+)"/, 1]
    assert_equal after_first, storage_files
  end

  def test_avatars_and_account_logo_variants_and_fallbacks
    # User avatar: uploaded PNG served as resized WebP, falls back to initials SVG when unattached.
    link = get("/rooms/1", as: @ada).body[%r{/users/[^"/]+--\h+/avatar}]
    avatar_att = seed_attachment("User", 1, "avatar", make_image(800, 600, ".png"), filename: "ada.png", content_type: "image/png")
    begin
      res = get_binary(link, as: @ada)
      assert_equal "200", res.code
      assert_equal "image/webp", res["content-type"]
      img = Vips::Image.new_from_buffer(res.body.b, "")
      assert_equal [512, 384], [img.width, img.height]
    ensure
      Server.db.execute("DELETE FROM active_storage_attachments WHERE id = ?", [avatar_att])
    end

    fallback = get(link, as: @ada)
    assert_equal "200", fallback.code
    assert_equal "image/svg+xml", fallback["content-type"]
    assert_includes fallback.body, ">A</text>"

    # Account logo: uploaded PNG served as 512 and 192 PNG variants, falls back to default logo.
    existing_account = Server.db.execute("SELECT id FROM accounts LIMIT 1").flatten.first
    account_id = existing_account || Server.insert(:accounts, name: "Campfire", join_code: "join123")
    logo_att = seed_attachment("Account", account_id, "logo", make_image(800, 600, ".png"), filename: "logo.png", content_type: "image/png")
    begin
      full = get_binary("/account/logo")
      assert_equal "200", full.code
      assert_equal "image/png", full["content-type"]
      full_img = Vips::Image.new_from_buffer(full.body.b, "")
      assert_equal [512, 384], [full_img.width, full_img.height]

      small = get_binary("/account/logo?size=small")
      assert_equal "200", small.code
      assert_equal "image/png", small["content-type"]
      small_img = Vips::Image.new_from_buffer(small.body.b, "")
      assert_equal [192, 144], [small_img.width, small_img.height]
    ensure
      Server.db.execute("DELETE FROM active_storage_attachments WHERE id = ?", [logo_att])
      Server.db.execute("DELETE FROM accounts WHERE id = ?", [account_id]) if existing_account.nil?
    end

    default_logo = get_binary("/account/logo")
    assert_equal "200", default_logo.code
    assert_equal "image/png", default_logo["content-type"]
  end

  def test_deleting_message_and_room_purges_blobs_variants_and_files
    png = make_image(120, 90, ".png")
    before_files = storage_files
    res = upload_file("/rooms/2/messages", png, filename: "temp.png", content_type: "image/png", as: @ada)
    msg_id = res.body[/id="message_(\d+)"/, 1].to_i
    att_id = res.body[%r{/attachments/(\d+)\?variant=thumb}, 1].to_i
    created_files = storage_files - before_files
    assert_equal 2, created_files.length, "expected original and thumbnail files on disk"

    assert_equal "200", delete("/messages/#{msg_id}", as: @ada).code
    assert_equal "404", get_binary("/attachments/#{att_id}", as: @ada).code
    assert_equal before_files, storage_files

    # Room deletion purges every attachment and variant in that room.
    room = post("/rooms/closeds", {"room[name]" => "Temp files"}, as: @ada)["location"][/\d+/].to_i
    before_room_files = storage_files
    2.times { |i| assert_equal "200", upload_file("/rooms/#{room}/messages", png, filename: "f#{i}.png", content_type: "image/png", as: @ada).code }
    assert_equal 4, (storage_files - before_room_files).length
    assert_equal "303", delete("/rooms/#{room}", as: @ada).code
    assert_equal before_room_files, storage_files
  end

  def test_streams_100mb_upload_and_download_with_flat_worker_memory
    size = 100 * 1024 * 1024
    Dir.mktmpdir("campfire-stream") do |dir|
      port = TCPServer.open("127.0.0.1", 0) { |s| s.addr[1] }
      db_path = File.join(dir, "campfire.sqlite3")
      files_dir = File.join(dir, "files")
      env = {
        "DATABASE_PATH" => db_path,
        "STORAGE_PATH" => files_dir,
        "SECRET_KEY_BASE" => "s" * 64,
        "MAX_UPLOAD_BYTES" => (110 * 1024 * 1024).to_s,
        "PORT" => port.to_s,
        "BIND" => "127.0.0.1",
        "WORKERS" => "1"
      }
      log_path = File.join(dir, "log")
      log = {out: [log_path, "a"], err: %i[child out], chdir: Server::ROOT}
      assert system(env, "#{Server::ROOT}/#{Server::COMMAND}", "migrate", **log), "migrate failed"

      db = SQLite3::Database.new(db_path)
      digest = Server.db.execute("SELECT password_digest FROM users WHERE id = 1").flatten.first
      db.execute("INSERT INTO users (id, name, email_address, password_digest, created_at, updated_at) VALUES (1, 'Ada', 'ada@example.test', ?, ?, ?)",
        [digest, Server::NOW, Server::NOW])
      db.execute("INSERT INTO rooms (id, name, type, creator_id, created_at, updated_at) VALUES (1, 'Big', 'Rooms::Open', 1, ?, ?)", [Server::NOW, Server::NOW])
      db.execute("INSERT INTO memberships (room_id, user_id, created_at, updated_at) VALUES (1, 1, ?, ?)", [Server::NOW, Server::NOW])
      db.close

      pid = spawn(env, "#{Server::ROOT}/#{Server::COMMAND}", **log)
      begin
        200.times do
          break if begin
            Net::HTTP.get_response("127.0.0.1", "/up", port).code == "200"
          rescue SystemCallError
            false
          end
          sleep 0.05
        end

        # Sign in on the dedicated server and warm up the single worker.
        login = Net::HTTP.post_form(URI("http://127.0.0.1:#{port}/session"), {"email_address" => "ada@example.test", "password" => Server::PASSWORD})
        assert_equal "302", login.code
        cookie = login["set-cookie"].split(";").first

        # Road forks the worker before the jobs process, so it has the lower pid.
        worker_pids = `pgrep -P #{pid}`.split.map(&:to_i)
        worker_pid = worker_pids.empty? ? pid : worker_pids.min
        # A forked worker counts only the pages it has touched. Upload and fetch a small file
        # first, so the baseline is a worker that has run this path, not one fresh from fork.
        warm = upload_file("/rooms/1/messages", "x" * 1024 * 1024, filename: "warm.bin", content_type: "application/octet-stream", as: cookie, port: port)
        assert_equal "200", warm.code
        warm_id = warm.body[%r{href="/attachments/(\d+)"}, 1]
        warm_get = Net::HTTP::Get.new("/attachments/#{warm_id}")
        warm_get["cookie"] = cookie
        assert_equal "200", Net::HTTP.start("127.0.0.1", port) { |http| http.request(warm_get) }.code
        rss_before_kb = rss_kb(worker_pid)
        peak_kb = rss_before_kb
        sampling = true
        sampler = Thread.new do
          while sampling
            cur = rss_kb(worker_pid)
            peak_kb = cur if cur > peak_kb
            sleep 0.02
          end
        end

        # Write a 100 MiB file on disk in 1 MiB chunks and hash it.
        payload_path = File.join(dir, "payload.bin")
        expected_sha = Digest::SHA256.new
        chunk = ("0123456789abcdef" * 65_536).b # 1 MiB
        File.open(payload_path, "wb") do |io|
          100.times do
            io.write(chunk)
            expected_sha.update(chunk)
          end
        end
        expected_hex = expected_sha.hexdigest

        # Stream multipart upload directly over a TCP socket without loading 100 MiB into RAM.
        boundary = "----CampfireStream#{SecureRandom.hex(8)}"
        head_part = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"big100.bin\"\r\nContent-Type: application/octet-stream\r\n\r\n".b
        tail_part = "\r\n--#{boundary}--\r\n".b
        total_length = head_part.bytesize + size + tail_part.bytesize

        response_body = nil
        TCPSocket.open("127.0.0.1", port) do |sock|
          sock.write("POST /rooms/1/messages HTTP/1.1\r\nHost: 127.0.0.1:#{port}\r\nCookie: #{cookie}\r\n" \
                     "Content-Type: multipart/form-data; boundary=#{boundary}\r\nContent-Length: #{total_length}\r\nConnection: close\r\n\r\n")
          sock.write(head_part)
          File.open(payload_path, "rb") do |io|
            while (buf = io.read(65_536))
              sock.write(buf)
            end
          end
          sock.write(tail_part)
          raw = sock.read
          status_line, response_body = raw.split("\r\n\r\n", 2)
          assert_match(%r{\AHTTP/1\.1 200\b}, status_line, "upload failed:\n#{status_line}\n#{File.read(log_path)}")
        end

        att_id = response_body[%r{href="/attachments/(\d+)"}, 1].to_i
        assert_operator att_id, :>, 0, response_body
        rss_after_upload_kb = rss_kb(worker_pid)

        # Stream download back in chunks and verify exact byte count and SHA-256.
        downloaded_bytes = 0
        downloaded_sha = Digest::SHA256.new
        Net::HTTP.start("127.0.0.1", port) do |http|
          req = Net::HTTP::Get.new("/attachments/#{att_id}")
          req["cookie"] = cookie
          http.request(req) do |res|
            assert_equal "200", res.code
            assert_equal size.to_s, res["content-length"]
            res.read_body do |part|
              downloaded_bytes += part.bytesize
              downloaded_sha.update(part)
            end
          end
        end

        assert_equal size, downloaded_bytes
        assert_equal expected_hex, downloaded_sha.hexdigest

        rss_after_download_kb = rss_kb(worker_pid)
        sampling = false
        sampler.join

        growth_mb = (peak_kb - rss_before_kb) / 1024.0
        download_growth_mb = (rss_after_download_kb - rss_after_upload_kb) / 1024.0
        # Growth, not the total: a worker starts at 43 MB on Linux. Natively it grows 25 to
        # 36 MB (more on macOS), far below the 100 MiB file. CRuby's malloc keeps freed chunk
        # buffers after the upload.
        ceiling_mb = ENV.fetch("CAMPFIRE_RUNTIME", "cruby") == "native" ? 50.0 : 160.0
        assert_operator growth_mb, :<, ceiling_mb,
          "expected flat worker RSS on 100 MiB transfer; before=#{rss_before_kb}KB upload=#{rss_after_upload_kb}KB download=#{rss_after_download_kb}KB peak=#{peak_kb}KB"
        assert_operator download_growth_mb, :<, 15.0,
          "expected streaming download to stay flat; upload=#{rss_after_upload_kb}KB download=#{rss_after_download_kb}KB"
      ensure
        sampling = false
        sampler&.join
        Process.kill("TERM", pid) rescue nil
        Process.wait(pid) rescue nil
      end
    end
  end

  private

  def get_binary(path, as: nil, **headers)
    req = Net::HTTP::Get.new(path)
    headers.each { |name, value| req[name.to_s.tr("_", "-")] = value }
    req["cookie"] = as if as
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    refute_equal "500", res.code, "GET #{path}\n#{Server.log.lines.last(10).join}"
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
    refute_equal "500", res.code, "POST #{path}\n#{Server.log.lines.last(10).join}"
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
    Server.db.execute(
      "INSERT INTO active_storage_blobs (key, filename, content_type, metadata, service_name, byte_size, checksum, created_at) " \
      "VALUES (?, ?, ?, ?, 'local', ?, ?, ?)",
      [key, filename, content_type, "{}", bytes.bytesize, Digest::MD5.base64digest(bytes.b), Server::NOW]
    )
    blob_id = Server.db.last_insert_row_id
    Server.db.execute(
      "INSERT INTO active_storage_attachments (name, record_type, record_id, blob_id, created_at) VALUES (?, ?, ?, ?, ?)",
      [name, record_type, record_id, blob_id, Server::NOW]
    )
    Server.db.last_insert_row_id
  end

  def storage_files
    return [] unless Dir.exist?(Server.storage_dir)
    Dir.glob("#{Server.storage_dir}/**/*").select { |p| File.file?(p) }.sort
  end

  def blob_count = Server.db.execute("SELECT COUNT(*) FROM active_storage_blobs").flatten.first

  def rss_kb(pid) = `ps -o rss= -p #{pid}`.strip.to_i
end
