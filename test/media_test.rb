# frozen_string_literal: true

require "securerandom"
require "vips"
require "test_helper"

# Byte ranges on attachments, so audio and video can seek.
class MediaTest < CampfireTest
  def setup
    @ada = sign_in("ada")
  end

  def test_a_range_of_an_attachment
    data = sound(5000)
    id = attach(data, "song.mp3", "audio/mpeg")
    full = fetch("/attachments/#{id}?inline=1")
    assert_equal ["200", "bytes", "private, no-cache"], [full.code, full["accept-ranges"], full["cache-control"]]

    part = fetch("/attachments/#{id}?inline=1", range: "bytes=0-99")
    assert_equal ["206", "bytes 0-99/5000", "100"], [part.code, part["content-range"], part["content-length"]]
    assert_equal data[0, 100], part.body
    assert_equal ["private, no-cache", full["etag"]], [part["cache-control"], part["etag"]]
    assert_match(/\Ainline;/, part["content-disposition"])

    assert_equal data[4990, 10], fetch("/attachments/#{id}?inline=1", range: "bytes=-10").body
    assert_equal data[4000..], fetch("/attachments/#{id}", range: "bytes=4000-").body

    same = fetch("/attachments/#{id}?inline=1", range: "bytes=10-19", if_range: full["etag"])
    assert_equal ["206", data[10, 10]], [same.code, same.body]
    changed = fetch("/attachments/#{id}?inline=1", range: "bytes=10-19", if_range: %("other"))
    assert_equal ["200", 5000], [changed.code, changed.body.bytesize]

    head = head("/attachments/#{id}?inline=1", range: "bytes=0-99")
    assert_equal ["206", "100", nil], [head.code, head["content-length"], head.body]
  end

  def test_a_bad_range
    id = attach(sound(5000), "song.mp3", "audio/mpeg")
    beyond = fetch("/attachments/#{id}?inline=1", range: "bytes=5000-")
    assert_equal ["416", "bytes */5000", ""], [beyond.code, beyond["content-range"], beyond.body.to_s]
    ["bytes=abc", "bytes=9-1", "bytes=0-1,4-5", "lines=0-1"].each do |range|
      res = fetch("/attachments/#{id}?inline=1", range: range)
      assert_equal ["200", 5000], [res.code, res.body.bytesize], range
    end
  end

  def test_a_range_of_a_thumbnail
    id = attach(Vips::Image.black(1600, 1000).add(90).cast(:uchar).write_to_buffer(".png").b, "photo.png", "image/png")
    whole = fetch("/attachments/#{id}?variant=thumb")
    part = fetch("/attachments/#{id}?variant=thumb", range: "bytes=0-11")
    assert_equal ["206", "bytes 0-11/#{whole.body.bytesize}", whole.body[0, 12]], [part.code, part["content-range"], part.body]
    assert_equal "private, no-cache", part["cache-control"]
  end

  def test_ranges_need_the_room
    id = attach(sound(500), "song.mp3", "audio/mpeg")
    name = "mallory#{SecureRandom.hex(4)}"
    person(name)
    res = fetch("/attachments/#{id}", range: "bytes=0-9", as: sign_in(name))
    assert_equal "404", res.code
  end

  private

  # An MP3 by its first bytes, which is all the server checks.
  def sound(size) = "ID3".b + Random.new(size).bytes(size - 3)

  def attach(data, filename, content_type)
    boundary = "----MediaTest#{SecureRandom.hex(8)}"
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"#{filename}\"\r\n".b +
      "Content-Type: #{content_type}\r\n\r\n".b + data.b + "\r\n--#{boundary}--\r\n".b
    req = Net::HTTP::Post.new("/rooms/1/messages")
    req["cookie"] = @ada
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = body
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    assert_equal "200", res.code, res.body
    res.body[%r{/attachments/(\d+)}, 1].to_i.tap { |id| assert_operator id, :>, 0, res.body }
  end

  def fetch(path, as: @ada, range: nil, if_range: nil) = binary(Net::HTTP::Get, path, as, range, if_range)
  def head(path, as: @ada, range: nil) = binary(Net::HTTP::Head, path, as, range, nil)

  def binary(method, path, as, range, if_range)
    req = method.new(path)
    req["cookie"] = as
    req["range"] = range if range
    req["if-range"] = if_range if if_range
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    refute_equal "500", res.code, "#{path}\n#{Server.log.lines.last(5).join}"
    res
  end
end
