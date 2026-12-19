# frozen_string_literal: true

require "test_helper"
%w[vendor/road vendor/spinoff vendor/spin-jobs].each { |dir| $LOAD_PATH.unshift(File.join(Server::ROOT, dir)) }
ENV["SECRET_KEY_BASE"] ||= "s" * 64
require_relative "../campfire/store/messages"

# Spinoff keeps every statement it prepares until the connection closes. A query with ids
# written into its SQL was a new statement for each page of messages, so a worker's memory
# grew with every message posted or page shown, by gigabytes under load.
class StoreTest < CampfireTest
  def test_a_new_page_of_messages_reuses_the_statements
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
  end

  private

  def statements = Campfire::Store.db.instance_variable_get(:@statements).size
end
