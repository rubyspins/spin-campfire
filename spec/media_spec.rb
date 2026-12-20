require "securerandom"
require "vips"
require "spec_helper"

# Byte ranges on attachments, so audio and video can seek.
module MediaHelpers
  # An MP3 by its first bytes, which is all the server checks.
  def sound(size) = "ID3".b + Random.new(size).bytes(size - 3)

  def attach(data, filename, content_type)
    boundary = "----MediaTest#{SecureRandom.hex(8)}"
    body = "--#{boundary}\r\nContent-Disposition: form-data; name=\"message[attachment]\"; filename=\"#{filename}\"\r\n".b +
           "Content-Type: #{content_type}\r\n\r\n".b + data.b + "\r\n--#{boundary}--\r\n".b
    req = Net::HTTP::Post.new("/rooms/1/messages")
    req["cookie"] = ada
    req["content-type"] = "multipart/form-data; boundary=#{boundary}"
    req.body = body
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    expect(res.code).to(eq("200"), res.body)
    res.body[%r{/attachments/(\d+)}, 1].to_i.tap { |id| expect(id).to(be > 0, res.body) }
  end

  def fetch(path, as: ada, range: nil, if_range: nil) = binary(Net::HTTP::Get, path, as, range, if_range)

  def head(path, as: ada, range: nil) = binary(Net::HTTP::Head, path, as, range, nil)

  def binary(method, path, as, range, if_range)
    req = method.new(path)
    req["cookie"] = as
    req["range"] = range if range
    req["if-range"] = if_range if if_range
    res = Net::HTTP.start("127.0.0.1", Server.port) { |http| http.request(req) }
    expect(res.code).not_to(eq("500"), "#{path}\n#{Server.log.lines.last(5).join}")
    res
  end
end

include MediaHelpers

describe "Byte ranges" do
  let(:ada) { sign_in("ada") }

  it "serves a range of an attachment" do
    data = sound(5000)
    id = attach(data, "song.mp3", "audio/mpeg")
    full = fetch("/attachments/#{id}?inline=1")
    expect([full.code, full["accept-ranges"], full["cache-control"]]).to eq(["200", "bytes", "private, no-cache"])

    part = fetch("/attachments/#{id}?inline=1", range: "bytes=0-99")
    expect([part.code, part["content-range"], part["content-length"]]).to eq(["206", "bytes 0-99/5000", "100"])
    expect(part.body).to eq(data[0, 100])
    expect([part["cache-control"], part["etag"]]).to eq(["private, no-cache", full["etag"]])
    expect(part["content-disposition"]).to match(/\Ainline;/)

    expect(fetch("/attachments/#{id}?inline=1", range: "bytes=-10").body).to eq(data[4990, 10])
    expect(fetch("/attachments/#{id}", range: "bytes=4000-").body).to eq(data[4000..])

    same = fetch("/attachments/#{id}?inline=1", range: "bytes=10-19", if_range: full["etag"])
    expect([same.code, same.body]).to eq(["206", data[10, 10]])
    changed = fetch("/attachments/#{id}?inline=1", range: "bytes=10-19", if_range: %("other"))
    expect([changed.code, changed.body.bytesize]).to eq(["200", 5000])

    head = head("/attachments/#{id}?inline=1", range: "bytes=0-99")
    expect([head.code, head["content-length"], head.body]).to eq(["206", "100", nil])
  end

  it "answers a bad range as Rails does" do
    id = attach(sound(5000), "song.mp3", "audio/mpeg")
    beyond = fetch("/attachments/#{id}?inline=1", range: "bytes=5000-")
    expect([beyond.code, beyond["content-range"], beyond.body.to_s]).to eq(["416", "bytes */5000", ""])
    ["bytes=abc", "bytes=9-1", "bytes=0-1,4-5", "lines=0-1"].each do |range|
      res = fetch("/attachments/#{id}?inline=1", range: range)
      expect([res.code, res.body.bytesize]).to(eq(["200", 5000]), range)
    end
  end

  it "serves a range of a thumbnail" do
    id = attach(Vips::Image.black(1600, 1000).add(90).cast(:uchar).write_to_buffer(".png").b, "photo.png", "image/png")
    whole = fetch("/attachments/#{id}?variant=thumb")
    part = fetch("/attachments/#{id}?variant=thumb", range: "bytes=0-11")
    expect([part.code, part["content-range"], part.body]).to eq(["206", "bytes 0-11/#{whole.body.bytesize}", whole.body[0, 12]])
    expect(part["cache-control"]).to eq("private, no-cache")
  end

  it "serves a range only to members of the room" do
    id = attach(sound(500), "song.mp3", "audio/mpeg")
    name = "mallory#{SecureRandom.hex(4)}"
    person(name)
    res = fetch("/attachments/#{id}", range: "bytes=0-9", as: sign_in(name))
    expect(res.code).to eq("404")
  end
end
