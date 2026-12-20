# frozen_string_literal: true

require "test_helper"
%w[vendor/road vendor/spinoff vendor/spin-jobs].each { |dir| $LOAD_PATH.unshift(File.join(Server::ROOT, dir)) }
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/store/messages"

# Spinoff caches prepared statements by SQL text. A query with ids
# written into its SQL was a new statement for each page of messages, so a worker's memory
# grew with every message posted or page shown, by gigabytes under load.
class StoreTest < CampfireTest
  def test_a_new_page_of_messages_reuses_the_statements
    old_path = ENV["DATABASE_PATH"]
    ENV["DATABASE_PATH"] = Server.db.filename
    ada = sign_in("ada")
    post("/rooms/1/messages", {"message[body]" => "<p>first</p>"}, as: ada)
    Campfire::Store::Messages.last_page(1)
    cached = statements
    post("/rooms/1/messages", {"message[body]" => "<p>second</p>"}, as: ada)
    assert_equal "<p>second</p>", Campfire::Store::Messages.last_page(1).last.body
    assert_equal cached, statements
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
  end

  # Every post looks for a retry inside its write transaction, so reading the whole room
  # there made posting slower as the room grew.
  def test_a_retry_is_found_without_reading_the_room
    plan = Server.db.execute("EXPLAIN QUERY PLAN #{Campfire::Store::Messages::RETRY}", [1, 1, "retry"]).map(&:last).join("\n")
    assert_includes plan, "USING COVERING INDEX campfire_messages_by_client_id"
  end

  def test_threads_take_turns_writing_and_a_nested_write_joins
    old_path = ENV["DATABASE_PATH"]
    ENV["DATABASE_PATH"] = Server.db.filename
    Server.db.execute("CREATE TABLE store_test_writes (n integer)")
    threads = Array.new(4) do |t|
      Thread.new do
        10.times { |n| Campfire::Store.write { Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [(t * 10) + n]) } }
      ensure
        Campfire::Store.close
      end
    end
    threads.each(&:join)
    Campfire::Store.write do
      Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [40])
      Campfire::Store.write { Campfire::Store.db.write("INSERT INTO store_test_writes VALUES (?)", [41]) }
    end
    assert_equal (0..41).to_a, Server.db.execute("SELECT n FROM store_test_writes ORDER BY n").flatten
  ensure
    Campfire::Store.close
    ENV["DATABASE_PATH"] = old_path
    Server.db.execute("DROP TABLE IF EXISTS store_test_writes")
  end

  def test_sizes_read_as_rails_writes_them
    require_relative "../campfire/sizes"
    {1 => "1 Byte", 900 => "900 Bytes", 1536 => "1.5 KB", 321_536 => "314 KB", 25 * 1024 * 1024 => "25 MB",
     11_010_048 => "10.5 MB", 1_610_612_736 => "1.5 GB"}.each do |bytes, label|
      assert_equal label, Campfire::Sizes.human_size(bytes)
    end
  end

  private

  def statements = Campfire::Store.db.instance_variable_get(:@statements).size
end
