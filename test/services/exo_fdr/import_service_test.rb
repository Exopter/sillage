require "test_helper"
require Rails.root.join("db/seeds/exowing_checklist")
require_relative "../../support/exo_fdr_binary"

class ExoFdr::ImportServiceTest < ActiveSupport::TestCase
  include ExoFdrBinary

  test "an identified SEAT recording fills only its checked campaign flight without Signal" do
    wing = campaign_aircraft
    wing.installations.create!(installable: Assembly.create!(name: "Wing"), installed_at: Time.current)
    version = ChecklistVersion.create!(phases: ExowingChecklist.phases("v07"), version_label: "V0.7", published_at: Time.current)
    operation = FlightOperation.create!(name: "Campaign", aircraft: wing, starts_on: Date.current, ends_on: Date.tomorrow,
      mothership: "Carrier", location: "Test", created_by: users(:julien), checklist_version: version)
    operation.team << users(:julien)
    configuration = create_fdr_functional_configuration(version: 2)
    system = Assembly.create!(fdr_component_type: "SYSTEMS", fdr_functional_configuration: configuration)
    seat = Assembly.create!(fdr_component_type: "SEAT", fdr_functional_configuration: configuration, parent: system)
    board = create_embedded_controller(assembly: seat, device_id: "ECU-10BDA3024404")
    assign_campaign_pilot(operation)
    flight = users(:julien).flights.create!(flight_operation: operation, flown_on: Date.current, flown_at: "09:30", status: "preparation", fdr: system)
    operation.checks.create!(flight:, list: "flight_1", item_key: "test", signer_name: "Operator", signed_at: Time.current, day: Date.current)
    binary = fdr_binary([ { sequence: 0, timestamp_us: 1_000_000, type: 2, payload: [ 5, 3, 0, 0, 1, 0, 0 ].pack("CCve4") } ])
    binary[42, 18] = [ "FL", flight.id, board.device_id.delete_prefix("ECU-") ].pack("a2Va12")
    binary[60, 4] = [ Zlib.crc32(binary[0, 60]) ].pack("V")
    imported = fdr_import(binary, device_id: board.device_id)
    assert_no_difference "Flight.count" do
      ExoFdr::ImportService.new(imported).call
    end
    assert_equal flight, imported.reload.target_flight
    assert_equal imported, flight.reload.flight_import
    assert_equal 1, flight.sensor_samples.count
    another = fdr_import(binary, device_id: board.device_id)
    ExoFdr::ImportService.new(another).call
    assert_nil another.reload.target_flight
    assert another.awaiting_campaign?
    assert_empty another.flights
    assert_raises(ExoFdr::Error) { another.include_in_flights! }
    assert_equal imported, flight.reload.flight_import
  end

  test "imports a distributed Seat recording with every module's samples attributed" do
    seat, central, airspeed = 0x0000C8BE85F61B44, 0x000050233AD9B4DC, 0x0000748583F61B44
    gps = [ 123_456, 2026, 7, 29, 10, 11, 6, 7, 80, 0, 3, 1, 0, 12,
      57_168_000, 441_994_000, 700_000, 642_000, 1_000, 1_500,
      20_000, 5_000, -1_000, 20_600, 3_600_000, 500, 10_000, 125 ].pack("VvC6Vl<C4l<4V2l<5V2v")
    imu = [ 5, 3, 0, 0, 1, 0, 0 ].pack("CCve4")
    pitot = [ "sensor-raw", 101_325.0, 1_730.0, 18.4, 53.2 ].pack("a11e4")
    wrap = ->(role, device, sequence, timestamp, kind, payload) { [ 0xD1F1, 1, role, device, 7, sequence, timestamp, 1, kind, payload.bytesize ].pack("vCCQ<VVQ<vCC") + payload }
    # Both leaves run exactly 4 s ahead of Seat.
    clock = ->(device, seat_us) { [ 0xC1F1, 1, 3, 1_234, device, 7, 0, seat_us, seat_us + 4_000_000, seat_us + 4_000_000 ].pack("vCCVQ<VVQ<3") }
    flight_import = fdr_import(fdr_binary([
      { sequence: 0, timestamp_us: 1_000_000, type: 32, payload: wrap.call(1, seat, 0, 1_000_000, 1, gps) },
      { sequence: 1, timestamp_us: 1_100_000, type: 33, payload: clock.call(central, 1_100_000) },
      { sequence: 2, timestamp_us: 1_100_000, type: 33, payload: clock.call(airspeed, 1_100_000) },
      { sequence: 3, timestamp_us: 6_000_000, type: 32, payload: wrap.call(2, central, 0, 6_000_000, 1, gps) },
      { sequence: 4, timestamp_us: 6_000_000, type: 32, payload: wrap.call(2, central, 1, 6_000_000, 2, imu) },
      { sequence: 5, timestamp_us: 6_500_000, type: 32, payload: wrap.call(3, airspeed, 0, 6_500_000, 3, pitot) }
    ]), device_id: "ECU-441BF685BEC8")
    ExoFdr::ImportService.new(flight_import).call

    assert_equal "imported", flight_import.reload.status
    flight = flight_import.flights.sole
    # Only Seat draws the track; Central's position is kept as a second observation.
    assert_equal 1, flight.track_points.count
    samples = flight.sensor_samples.order(:elapsed_seconds).to_a
    assert_equal [ "CENTRAL:GPS_PVT", "CENTRAL:IMU:rotation_vector", "AIRSPEED" ].sort, samples.map(&:sensor_type).sort
    pitot_sample = samples.find { |sample| sample.sensor_type == "AIRSPEED" }
    assert_equal [ "airspeed", "ECU-441BF6838574" ], pitot_sample.readings.values_at("source_role", "source_device_id")
    assert_in_delta 53.2, pitot_sample.readings.fetch("airspeed_m_s")
    # Leaf time 6.5 s is Seat time 2.5 s, 1.5 s after the first Seat record.
    assert_in_delta 1.5, pitot_sample.elapsed_seconds, 0.001
    assert_equal "central", samples.find { |sample| sample.sensor_type == "CENTRAL:GPS_PVT" }.readings.fetch("source_role")
  end

  test "imports retain the capture-time system and modules after reassignment" do
    configuration = create_fdr_functional_configuration(version: 2)
    create = ->(role) { Assembly.create!(fdr_component_type: role, fdr_functional_configuration: configuration) }
    system = create.call("SYSTEMS")
    later_system = create.call("SYSTEMS")
    main = create.call("SEAT")
    central = create.call("CENTRAL")
    later_central = create.call("CENTRAL")
    board = EmbeddedController.create!(device_id: "ECU-ABC123")
    travel_to Time.utc(2026, 7, 1) do
      FdrIdentity::BindBoard.new(assembly: main, controller: board).call
      main.update!(parent: system)
      central.update!(parent: system)
    end
    travel_to Time.utc(2026, 8, 1) do
      main.update!(parent: later_system)
      central.update!(parent: nil)
      later_central.update!(parent: system)
    end
    gps = [ 123_456, 2026, 7, 29, 10, 11, 6, 7, 80, 0, 3, 1, 0, 12,
      57_168_000, 441_994_000, 700_000, 642_000, 1_000, 1_500,
      20_000, 5_000, -1_000, 20_600, 3_600_000, 500, 10_000, 125 ].pack("VvC6Vl<C4l<4V2l<5V2v")
    flight_import = fdr_import(fdr_binary([
      { sequence: 0, timestamp_us: 1_000_000, type: 1, payload: gps },
      { sequence: 1, timestamp_us: 2_000_000, type: 2, payload: [ 5, 3, 0, 0, 1, 0, 0 ].pack("CCve4") }
    ]))
    ExoFdr::ImportService.new(flight_import).call
    detail = flight_import.reload.details.fetch("files").first
    assert_equal main.serial_number, detail.dig("recorder_identity", "assembly", "serial_number")
    assert_equal system.serial_number, detail.dig("recorder_identity", "assembly", "system", "serial_number")
    assert_equal system.serial_number, detail.dig("system_configuration", "serial_number")
    assert_equal [ central.serial_number, main.serial_number ], detail.dig("system_configuration", "assemblies").map { |mod| mod.fetch("serial_number") }
    assert_equal later_system, main.reload.parent
  end

  test "preserves I2C fault evidence and unavailable temperature through import" do
    payload = [ 1, 4, 2, 255, 84, 3, 3, 7, [ "54800200000000" ].pack("H*"), 84,
      25_123, 100, 50, 2, *(1..10), 1_234_567_890_123, 0.25, Float::NAN, 0 ].pack("C8a7CV14Q<e2l<")
    flight_import = fdr_import(fdr_binary([
      { type: 6, payload:, timestamp_us: 1_234_567_891_123, sequence: 0 }
    ]), included_in_flights_at: Time.current)
    ExoFdr::ImportService.new(flight_import).call
    sample = flight_import.flights.sole.sensor_samples.sole
    assert_equal "AIRSPEED_DIAGNOSTIC", sample.sensor_type
    assert_equal "short_read", sample.readings.fetch("failure_reason")
    assert_equal 255, sample.readings.fetch("i2c_error")
    assert_equal "54800200000000", sample.readings.fetch("raw_hex")
    assert_equal 4, sample.readings.fetch("short_read_count")
    assert_equal 1_234_567_890_123, sample.readings.fetch("failure_timestamp_us")
    assert_nil sample.readings.fetch("accepted_temperature_c")
    assert_equal "technical", flight_import.activity_classification
    assert_equal flight_import.source_files.first.blob_id, sample.source_blob_id
  end

  test "preserves the recorded IMU frame and values through import without a second rotation" do
    readings = [ [ 0, 0.2, -0.4, 0.4, 0.8 ], [ 1, -0.4, 0.2, -0.4, 0.8 ], [ 99, 0.2, -0.4, 0.4, 0.8 ] ]
    binary = fdr_binary(readings.each_with_index.map do |values, sequence|
      { type: 2, payload: [ 5, 3, *values ].pack("CCve4"), timestamp_us: (1 + sequence * 5) * 1_000_000, sequence: }
    end)
    flight_import = fdr_import(binary)
    ExoFdr::ImportService.new(flight_import).call
    samples = flight_import.flights.sole.sensor_samples.ordered
    assert_equal [ "sensor_native", "body_frd_ned", "unknown_99" ], samples.map { |sample| sample.readings.fetch("coordinate_frame") }
    samples.zip(readings).each do |sample, (frame_id, *axes)|
      assert_equal "IMU:rotation_vector", sample.sensor_type
      assert_equal frame_id, sample.readings.fetch("frame_id")
      %w[x y z w].zip(axes).each { |axis, value| assert_in_delta value, sample.readings.fetch(axis), 1e-6 }
    end
  end

  test "imports GPS without UTC and preserves relative sample times" do
    current = Assembly.create!(name: "Current recorder", assembly_method: "PERF", fdr_functional_configuration: create_fdr_functional_configuration)
    create_embedded_controller(assembly: current, device_id: "ECU-ABC123")
    payload = [ 123_456, 2026, 7, 29, 10, 11, 12, 0, 80, 0, 3, 1, 0, 12,
      57_168_000, 441_994_000, 700_000, 642_000, 1_000, 1_500,
      20_000, 5_000, -1_000, 20_600, 3_600_000, 500, 10_000, 125 ].pack("VvC6Vl<C4l<4V2l<5V2v")
    binary = fdr_binary([ 1, 6, 11 ].each_with_index.map do |time, sequence|
      { type: 1, payload:, timestamp_us: time * 1_000_000, sequence: }
    end)
    flight_import = fdr_import(binary)
    ExoFdr::ImportService.new(flight_import).call
    flight = flight_import.flights.sole
    assert_nil flight.started_at
    assert_nil flight.ended_at
    assert_nil flight.display_started_at
    assert_includes ApplicationController.helpers.logbook_date(flight), "Data unavailable"
    flight_import.update!(log_started_at: Time.utc(2026, 7, 29))
    assert_nil flight.reload.display_started_at, "a timestamp from another source segment must not date this flight"
    assert_equal [ 0, 5, 10 ], flight.track_points.ordered.pluck(:elapsed_seconds)
    assert_equal 10, flight.duration_seconds
    assert_match(/no absolute timestamp/, flight.configuration_snapshot.fetch("unavailable_reason"))
    assert_nil flight_import.details.dig("files", 0, "recorder_identity")
    assert_equal "Historical FDR identity unavailable", flight_import.recorder_label
  end

  test "imports sensor-only recordings and deduplicates shared recovery segments across imports" do
    fixture = recovery_fixture
    imports = fixture[:segments].map do |segment|
      fdr_import(fdr_binary(segment[:records], boot_id: fixture[:boot_id]))
    end
    imports.each { |flight_import| ExoFdr::ImportService.new(flight_import).call }
    recording = FdrRecording.find_by!(boot_id: fixture[:boot_id])
    samples = SensorSample.where(fdr_recording_id: recording.id).order(:fdr_sequence)
    assert_equal fixture[:expected_sequences], samples.pluck(:fdr_sequence)
    assert_equal [ 1_000_000, 6_000_000, 11_000_000 ], samples.pluck(:fdr_timestamp_us)
    assert_equal imports.map { |entry| entry.source_files.first.blob_id }.sort, samples.reorder(nil).distinct.pluck(:source_blob_id).sort
    assert_equal 1, imports.last.details.dig("files", 0, "recovery", "duplicate_records")
    assert_equal [ 1, 1 ], imports.map { |entry| entry.flights.count }, "source boundaries must remain distinct"
    assert_equal 5, imports.first.flights.sole.duration_seconds
    assert_nil imports.first.flights.sole.started_at

    replay = fdr_import(fdr_binary(fixture[:segments].first[:records], boot_id: fixture[:boot_id]))
    assert_no_difference -> { Flight.count } do
      ExoFdr::ImportService.new(replay).call
    end
    assert replay.imported?
  end

  test "a late UTC fix anchors the full recording including earlier and later sensor samples" do
    original = Assembly.create!(name: "Original recorder", assembly_method: "PERF", fdr_functional_configuration: create_fdr_functional_configuration)
    current = Assembly.create!(name: "Current recorder", assembly_method: "PERF", fdr_functional_configuration: original.fdr_functional_configuration)
    function = Function.find_or_create_by!(code: "CONTROLLER") { |record| record.name = "Controller" }
    part = Part.create!(function:, model: "XIAO ESP32S3")
    create_embedded_controller(part:, device_id: "ECU-ABC123")
    part.install_in!(original, at: Time.utc(2026, 7, 1))
    part.remove_from_assembly!(at: Time.utc(2026, 8, 1))
    part.install_in!(current, at: Time.utc(2026, 8, 2))
    travel_to Time.utc(2026, 7, 28) do
      original.update!(imu_mount_profile: Imu::Mount::BELLY)
    end
    travel_to Time.utc(2026, 7, 28, 12) do
      original.record_imu_zero!({ "quaternion" => [ 1, 0, 0, 0 ], "roll" => 0.0, "pitch" => 0.0 }, user: users(:julien))
    end
    travel_to Time.utc(2026, 7, 30) do
      original.update!(imu_mount_profile: Imu::Mount::NATIVE)
    end
    gps_payload = [ 123_456, 2026, 7, 29, 10, 11, 6, 7, 80, 0, 3, 1, 0, 12,
      57_168_000, 441_994_000, 700_000, 642_000, 1_000, 1_500,
      20_000, 5_000, -1_000, 20_600, 3_600_000, 500, 10_000, 125 ].pack("VvC6Vl<C4l<4V2l<5V2v")
    invalid_utc = gps_payload.dup
    invalid_utc[4, 2] = [ 2020 ].pack("v")
    invalid_utc.setbyte(11, 0xf0)
    imu_payload = [ 5, 3, 0, 0, 1, 0, 0 ].pack("CCve4")
    binary = fdr_binary([
      { sequence: 0, timestamp_us: 1_000_000, type: 2, payload: imu_payload },
      { sequence: 1, timestamp_us: 2_000_000, type: 1, payload: invalid_utc },
      { sequence: 2, timestamp_us: 7_000_000, type: 1, payload: gps_payload },
      { sequence: 3, timestamp_us: 8_000_000, type: 2, payload: imu_payload }
    ])
    flight_import = fdr_import(binary)
    ExoFdr::ImportService.new(flight_import).call
    flight = flight_import.flights.sole
    assert_equal Time.utc(2026, 7, 29, 10, 11, 0), flight.started_at
    assert_equal flight.started_at, flight_import.reload.log_started_at
    assert_match(/\AP#{flight.pilot_id}-S\d+\z/, flight.code)
    assert_equal "ExoFDR 2026-07-29 10:11", flight.name
    assert_equal flight.started_at + 7, flight.ended_at
    assert_equal [ 1, 6 ], flight.track_points.ordered.pluck(:elapsed_seconds)
    assert_equal [ flight.started_at + 1, flight.started_at + 6 ], flight.track_points.ordered.pluck(:recorded_at)
    assert_equal [ 0, 7 ], flight.sensor_samples.ordered.pluck(:elapsed_seconds)
    assert_equal [ flight.started_at, flight.started_at + 7 ], flight.sensor_samples.ordered.pluck(:recorded_at)
    assert_equal [ Imu::Mount::BELLY ], flight.sensor_samples.map { |s| s.readings["mount_profile"] }.uniq,
      "SD import resolves the capture-time mounting and installation, not the current assembly or profile"
    assert_equal [ [ 1, 0, 0, 0 ] ], flight.sensor_samples.map { |s| s.readings["mount_zero"] }.uniq,
      "SD import tags samples with the wing zero active at capture time"
    assert_nil original.reload.imu_zero_at, "returning to native axes ended the zero"
    assert_equal 7, flight.duration_seconds
    assert_equal original.serial_number, flight_import.details.dig("files", 0, "recorder_identity", "assembly", "serial_number")
    assert_equal "ECU-ABC123", flight_import.details.dig("files", 0, "recorder_identity", "device_id")
    assert_equal "#{original.serial_number}", flight_import.recorder_label
  end

  test "a replayed UTC anchor preserves the physical origin of a rotated file" do
    gps = [ 123_456, 2026, 7, 29, 10, 11, 6, 7, 80, 0, 3, 1, 0, 12,
      57_168_000, 441_994_000, 700_000, 642_000, 1_000, 1_500,
      20_000, 5_000, -1_000, 20_600, 3_600_000, 500, 10_000, 125 ].pack("VvC6Vl<C4l<4V2l<5V2v")
    anchor = { sequence: 1, timestamp_us: 7_000_000, type: 1, payload: gps }
    import = fdr_import(
      fdr_binary([ { sequence: 0, timestamp_us: 1_000_000 }, anchor ]),
      fdr_binary([ anchor, { sequence: 2, timestamp_us: 8_000_000 } ])
    )
    ExoFdr::ImportService.new(import).call
    rotated = import.flights.order(:id).last
    assert_equal Time.utc(2026, 7, 29, 10, 11, 6), rotated.started_at
    assert_equal [ 1 ], rotated.sensor_samples.pluck(:elapsed_seconds)
    assert_equal [ Time.utc(2026, 7, 29, 10, 11, 7) ], rotated.sensor_samples.pluck(:recorded_at)
    assert_equal 0, import.details.dig("files", 1, "recovery", "sequence_gaps")
    assert_equal 1, import.details.dig("files", 1, "recovery", "duplicate_records")
  end

  test "deduplicates a multi-file manual import without conflating unidentified recorders" do
    fixture = recovery_fixture
    binaries = fixture[:segments].map { |segment| fdr_binary(segment[:records], boot_id: fixture[:boot_id]) }
    first = fdr_import(*binaries, device_id: nil)
    ExoFdr::ImportService.new(first).call
    assert_equal 3, SensorSample.where(flight: first.flights).count
    other = fdr_import(binaries.first, device_id: nil)
    ExoFdr::ImportService.new(other).call
    assert_equal 2, SensorSample.where(flight: other.flights).count
  end

  test "same boot and sequence on another recorder remain distinct" do
    binary = fdr_binary([ { sequence: 0, timestamp_us: 1_000_000 } ])
    [ "ECU-ABC123", "ECU-ABC124" ].each do |device_id|
      flight_import = fdr_import(binary, device_id:)
      ExoFdr::ImportService.new(flight_import).call
      assert_equal 1, flight_import.flights.sole.sensor_samples.count
    end
  end

  test "repeated processing is idempotent and keeps the original flight" do
    flight_import = fdr_import(fdr_binary([ { sequence: 0, timestamp_us: 1_000_000 } ]))
    ExoFdr::ImportService.new(flight_import).call
    original = flight_import.flights.sole.id
    ExoFdr::ImportService.new(FlightImport.find(flight_import.id)).call
    assert_equal original, flight_import.flights.sole.id
  end
  test "anchors intermittent invalid UTC samples to the monotonic recording timeline" do
    records = [
      { "type" => "unknown", "timestamp_us" => 1_000_000 },
      gps_record(timestamp_us: 2_000_000, longitude_deg_e7: 10_000_000),
      gps_record(
        timestamp_us: 7_000_000,
        longitude_deg_e7: 60_000_000,
        utc: Time.utc(2026, 8, 18, 12, 0, 6)
      ),
      gps_record(timestamp_us: 8_000_000, longitude_deg_e7: 70_000_000),
      gps_record(
        timestamp_us: 9_000_000,
        longitude_deg_e7: 80_000_000,
        utc: Time.utc(2026, 8, 18, 12, 0, 8)
      )
    ]
    service = ExoFdr::ImportService.new(nil)

    points, = service.send(:records_to_samples, records)

    assert_equal Time.utc(2026, 8, 18, 12, 0, 0), service.send(:started_at_for, records)
    assert_equal [
      Time.utc(2026, 8, 18, 12, 0, 1),
      Time.utc(2026, 8, 18, 12, 0, 6),
      Time.utc(2026, 8, 18, 12, 0, 7),
      Time.utc(2026, 8, 18, 12, 0, 8)
    ], points.map { |point| point.fetch(:recorded_at) }
    assert_equal points.map { |point| point.fetch(:recorded_at) }.sort,
      points.map { |point| point.fetch(:recorded_at) }
  end

  private

  def gps_record(timestamp_us:, longitude_deg_e7:, utc: nil)
    {
      "type" => "gps_pvt",
      "timestamp_us" => timestamp_us,
      "utc_valid" => utc ? 7 : 0,
      "year" => utc&.year,
      "month" => utc&.month,
      "day" => utc&.day,
      "hour" => utc&.hour,
      "minute" => utc&.min,
      "second" => utc&.sec,
      "nano_seconds" => utc&.nsec.to_i,
      "latitude_deg_e7" => 440_000_000,
      "longitude_deg_e7" => longitude_deg_e7,
      "height_msl_mm" => 200_000,
      "velocity_north_mm_s" => 0,
      "velocity_east_mm_s" => 50_000,
      "velocity_down_mm_s" => 0,
      "horizontal_accuracy_mm" => 1_000,
      "vertical_accuracy_mm" => 1_500,
      "speed_accuracy_mm_s" => 500,
      "heading_motion_deg_e5" => 9_000_000,
      "heading_accuracy_deg_e5" => 10_000,
      "fix_type" => 3,
      "satellites" => 12
    }
  end
end
