require "test_helper"
require Rails.root.join("db/migrate/20261216174000_migrate_tunnel_archives_and_flight_codes")

class TunnelCampaignMigrationTest < ActionDispatch::IntegrationTest
  test "November tunnel folders retain flights, explicit access and recording identity" do
    user = users(:julien)
    sign_in_as_admin user
    wing = campaign_aircraft
    wing.update_columns(registration: "EXOWING - SN_001", wing_number: 1)
    ApplicationRecord.connection.execute("ALTER TABLE flight_folders DROP CONSTRAINT flight_folder_visibility, ADD CONSTRAINT flight_folder_visibility CHECK (visibility IS NOT NULL)")
    Flight.where("code LIKE 'FLT-%'").update_all("code = 'fixture-' || id")
    attrs = { user_id: user.id, pilot_id: users(:member).id, aircraft_id: wing.id, location: "Inclined Slovenia" }
    [ "Tunnel testing Nov.2026", "Flight Club" ].each_with_index do |name, i|
      folder = user.flight_folders.create!(name: name)
      folder.update_column(:visibility, i.zero? ? "shared" : "club")
      folder.members << users(:member) if i.zero?
      Flight.insert_all!((i.zero? ? 57 : 37).times.map { |n| attrs.merge(folder_id: folder.id, environment: "tunnel", status: "analysed", started_at: Time.utc(2026, 11, 16)+n.hours, code: format("FLT-2026-%03d", 100*i+n)) })
    end

    sources = 11.times.map do |index|
      source = FlightImport.create!(user: user, activity_classification: "technical",
        activity_summary: { reason: "retained_tunnel_source_archive" }, source_filename: "FLT-2026-100.bin",
        details: { signal_reconciliation: { source_flight_id: 91, source_flight_code: "FLT-2026-399" } })
      Flight.insert!(attrs.merge(flight_import_id: source.id, code: "FLT-2026-#{300 + index}"))
      source
    end
    source = sources.first
    personal = attrs.except(:aircraft_id)
    Flight.insert_all!(17.times.map { |index| personal.merge(code: "FLT-2026-#{400 + index}") })
    sky = FlightOperation.create!(aircraft: wing, name: "Sky", location: "Test", mothership: "Carrier",
      starts_on: Date.current, ends_on: Date.tomorrow)
    Flight.insert_all!(6.times.map do |index|
      attrs.merge(flight_operation_id: sky.id, folder_id: sky.flight_folder.id, campaign_number: index + 1,
        code: "FLT-2026-#{500 + index}")
    end)

    ActiveRecord::Migration.suppress_messages { MigrateTunnelArchivesAndFlightCodes.new.migrate(:up) }
    assert_equal "E001-T02-F01.bin", source.reload.source_filename
    assert_equal "F-91", source.details.dig("signal_reconciliation", "source_flight_code")
    assert_equal "R-#{source.id}", Flight.find_by!(flight_import_id: source.id).code
    assert_equal 11, Flight.where(flight_import_id: sources.map(&:id)).where("code LIKE 'R-%'").count
    assert_equal "E001-S01-F06", sky.flights.order(:campaign_number).last.code
    assert_equal "P#{users(:member).id}-S18", Flight.create!(user: users(:member)).code
    assert_not Flight.exists?([ "code LIKE ?", "FLT-%" ])
    campaign = FlightOperation.find_by!(reference: "E001-T02")
    assert_equal "Tunnel | Testing Nov.2026 - Flight Club", campaign.name
    assert_equal campaign.name, campaign.flight_folder.name
    assert_equal 37, campaign.flights.count
    assert campaign.closed?
    assert campaign.flight_folder.visible_to?(users(:member))
    assert_equal [ user.id, users(:member).id ].sort, campaign.team.ids.sort
    assert_equal "E001-T02-F37", campaign.flights.order(:started_at).last.code
    assert_not FlightFolder.exists?(visibility: "club")
    engineering = FlightOperation.find_by!(reference: "E001-T01")
    assert_equal "Tunnel | Testing Nov.2026 - Engineering", engineering.name
    assert_equal engineering.name, engineering.flight_folder.name
    assert_equal 57, engineering.flights.count
    assert campaign.followed_by?(users(:member))
    get flight_operation_path(campaign)
    assert_response :success
    assert_select "a[href*='checklist']", count: 0
    assert_includes response.body, "E001-T02"
    assert_includes response.body, "Flight 37"
  end
end
