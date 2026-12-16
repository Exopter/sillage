require "test_helper"

class FlightClubFolderTest < ActiveSupport::TestCase
  test "club membership alone grants no folder access" do
    owner = users(:julien)
    member = users(:member)
    assert member.member?
    folder = owner.flight_folders.create!(name: "Flight Club", visibility: "shared")
    assert_not folder.update(visibility: "club")
    assert_not_includes FlightFolder.visible_to(member), folder
    assert_not folder.reload.visible_to?(member)
    folder.members << member
    assert_includes FlightFolder.visible_to(member), folder
  end
end
