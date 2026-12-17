# frozen_string_literal: true

require "test_helper"

class RoomsTest < CampfireTest
  def test_shows_a_room_to_its_members
    res = get("/rooms/#{PRIVATE}", as: sign_in("ada"))
    assert_equal "200", res.code
    assert_includes res.body, %(id="messages_room_1")
  end

  def test_hides_a_room_from_everyone_else
    eve = sign_in("eve")
    assert_equal "404", get("/rooms/#{PRIVATE}", as: eve).code
    assert_equal "404", get("/rooms/999", as: eve).code
  end
end
