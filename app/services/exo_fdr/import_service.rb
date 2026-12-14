require "set"
require "stringio"

module ExoFdr
  class ImportService
    class << self
      def create!(uploaded_files, user: Current.user, aircraft: nil, target_flight: nil)
        FlightImports::SourceBuilder.create!(
          uploaded_files,
          user:,
          import_type: "exofdr",
          error_class: Error,
          empty_message: "Select an ExoFDR binary file.",
          aircraft:,
          target_flight:,
          content_type: ->(_file) { "application/octet-stream" }
        )
      end
    end

    def initialize(flight_import)
      @flight_import = flight_import
    end

    def call
      FlightImports::Processor.new(
        @flight_import,
        error_class: Error,
        missing_source_message: "No ExoFDR file is attached to this import."
      ).call do
        import!
      end
      FdrRecordingActivityJob.perform_later(@flight_import) if @flight_import.activity_classification == "moving"
      Signal::ReconcileRecording.new(@flight_import).call
      @flight_import
    end

    private

    def import!
      blobs = @flight_import.source_files.attachments.includes(:blob).map(&:blob)
      files = []
      @seen_sequences = Hash.new { |sets, boot_id| sets[boot_id] = SequenceSet.new }
      @next_sequence_by_boot = {}
      # Lock all recorder boots in a stable order, without retaining decoded records.
      headers = blobs.map { |blob| Decoder.new(StringIO.new(blob.download_chunk(0...Decoder::FILE_HEADER_SIZE))).header }
      # A copied or renamed segment retains both identities in its CRC-protected header.
      devices = headers.pluck("device_id").uniq
      if @flight_import.device_id.blank? && devices.one? && devices.first && headers.all? { |header| header["flight_id"] || header["segment_index"] }
        @flight_import.update!(device_id: devices.first)
      end
      recordings = headers.to_h do |header|
        boot_id = header.fetch("boot_id")
        [ boot_id, FdrRecording.create_or_find_by!(user: @flight_import.user, recorder_key:, boot_id:) ]
      end
      recordings.values.uniq.sort_by(&:id).each(&:lock!)
      sources = []
      blobs.zip(headers).each do |blob, header|
        sources << decode_source(blob, header)
      end
      activity = RecordingActivity.new(@flight_import).summarize(sources.map { |source| source.fetch(:activity) })
      @flight_import.update!(activity_classification: activity.fetch("classification"), activity_summary: activity)
      flight_ids = headers.pluck("flight_id").uniq
      if flight_ids.one? && flight_ids.first && headers.all? { |h| h["device_id"] == @flight_import.device_id } &&
          @flight_import.user.signal_sessions.where(flight_id: flight_ids.first)
            .where("station_metadata ->> 'recorder_device_id' = ?", @flight_import.device_id).exists?
        @flight_import.update!(included_in_flights_at: @flight_import.included_in_flights_at || Time.current,
          details: @flight_import.details.to_h.merge("signal_flight_id" => flight_ids.first))
      end
      if !@flight_import.target_flight_id && (matched = Signal::SegmentMatch.flight_id(@flight_import, headers))
        @flight_import.update!(included_in_flights_at: @flight_import.included_in_flights_at || Time.current,
          details: @flight_import.details.to_h.merge("signal_flight_id" => matched))
        # One monotonic timeline across file rotations, including segments without GNSS.
        if sources.many? && recordings.one?
          sources.sort_by! { |source| source.fetch(:header).fetch("segment_index") }
          @timeline = RecordingClock.new
          sources.each { |source| source.fetch(:records).each { |record| @timeline.observe(record) } }
          @combined_points = FlightImports::SampleBuffer.new
          @combined_sensors = FlightImports::SampleBuffer.new
        end
      end
      # A phone checklist can identify a campaign flight without a Signal session.
      attach_campaign_recording(sources.first) if sources.one? && !@flight_import.target_flight_id
      set_aside = @flight_import.automatically_set_aside?
      @flight_import.flights.where.not(id: @flight_import.target_flight_id).destroy_all unless set_aside
      sources.each.with_index(1) do |source, index|
        header = source.fetch(:header)
        files << import_file(source, recordings.fetch(header.fetch("boot_id")), index, set_aside:)
      end
      if @timeline && (!@combined_points.empty? || !@combined_sensors.empty?)
        FlightImports::FlightWriter.new(flight_import: @flight_import, name: "ExoFDR", started_at: @timeline.started_at,
          track_points: @combined_points, sensor_samples: @combined_sensors).call
      end
      @flight_import.update!(
        status: "imported",
        firmware_version: headers.first["firmware"],
        log_started_at: sources.first&.fetch(:clock)&.started_at,
        details: @flight_import.details.to_h.merge(
          "format" => "exofdr_binary_v#{headers.first.fetch('format_version')}", "files" => files,
          "ignored" => set_aside, "duration_seconds" => activity.fetch("duration_seconds")
        )
      )
    ensure
      @combined_points&.close
      @combined_sensors&.close
      sources&.each { |source| source.fetch(:records).close }
      @seen_sequences&.each_value(&:close)
    end

    def attach_campaign_recording(source)
      header = source.fetch(:header)
      return unless header["flight_id"] && header["device_id"].present? && header["device_id"] == @flight_import.device_id

      flight = Flight.lock.find_by(id: header["flight_id"], status: "preparation", flight_import_id: nil)
      return unless flight&.flight_operation_id && flight.fdr_id && !flight.started_at
      user = @flight_import.user
      return unless flight.visible_to?(user)
      return unless flight.owned_by?(user) || flight.flight_operation.crew_members.any? { |member|
        member.user_id == user.id && member.role.in?(%w[pilot flightOperator]) && member.active_holder?
      }
      return if flight.signal_sessions.exists? || flight.track_points.exists? || flight.sensor_samples.exists?
      return unless flight.flight_operation.checks.signed.exists?(flight_id: flight.id)

      at = source.fetch(:clock).started_at
      return if at && flight.flown_on && flight.flight_operation.today(at) != flight.flown_on

      board = EmbeddedController.find_by(device_id: header["device_id"])
      seat = at ? board&.assembly_at(at) : board&.assembly
      return unless seat&.fdr_component_type == "SEAT" && seat.fdr_system_at(at)&.id == flight.fdr_id

      @flight_import.update!(target_flight: flight, included_in_flights_at: Time.current)
    end

    def decode_source(blob, header)
      records = FlightImports::SampleBuffer.new(symbolize_keys: false)
      sync = @flight_import.details.to_h["sync"]
      clock = RecordingClock.new
      assessment = ActivityAssessment.new
      observe = lambda do |record|
        clock.observe(record)
        assessment.observe(record)
      end
      stats = blob.open do |io|
        decoder = Decoder.new(io, recover: !sync, source_file: blob.filename.to_s,
          seen_sequences: @seen_sequences, next_sequence_by_boot: @next_sequence_by_boot, on_record: observe)
        decoder.each_record { |record| records << record }
        decoder.stats
      end
      if sync && %w[skipped_bytes partial_tail_bytes].any? { |key| stats.fetch(key).positive? }
        raise Error, "The synchronized ExoFDR file contains damaged or truncated data."
      end
      activity = assessment.result(stats:).merge("boot_id" => header.fetch("boot_id"), "filename" => blob.filename.to_s)
      { blob:, header:, records:, clock:, stats:, activity: }
    rescue StandardError
      records&.close
      raise
    end

    def import_file(source, recording, index, set_aside:)
      blob, header, records, clock, stats = source.values_at(:blob, :header, :records, :clock, :stats)
      started_at = clock.started_at
      if @flight_import.details.to_h["sync"]
        resolution = FdrIdentity::Resolve.new(@flight_import.device_id, at: started_at).call
        @flight_import.update!(aircraft: resolution.aircraft)
      end
      unless set_aside
        points = @combined_points || FlightImports::SampleBuffer.new
        sensors = @combined_sensors || FlightImports::SampleBuffer.new
        origin_us = (@timeline || clock).origin_us.to_i
        records.each_slice(FlightImports::FlightWriter::INSERT_BATCH_SIZE) do |batch|
          unique = unreplayed_records(batch, recording)
          stats["duplicate_records"] += batch.size - unique.size
          batch_points, batch_sensors = records_to_samples(unique, recording:, blob:, origin_us:, recording_started_at: (@timeline || clock).started_at)
          batch_points.each { |point| points << point }
          batch_sensors.each { |sample| sensors << sample }
        end
        if !@timeline && (!points.empty? || !sensors.empty?)
          FlightImports::FlightWriter.new(
            flight_import: @flight_import,
            name: [ "ExoFDR", started_at&.in_time_zone&.strftime("%Y-%m-%d %H:%M") || "session #{index}" ].join(" "),
            started_at:, track_points: points, sensor_samples: sensors, replace_target: index == 1
          ).call
        end
      end
      controller = EmbeddedController.find_by(device_id: @flight_import.device_id) if started_at && @flight_import.device_id.present?
      identity = controller&.recorder_identity(at: started_at)&.slice(:device_id, :assembly)
      system = controller&.assembly_at(started_at)&.fdr_system_at(started_at)
      { "filename" => blob.filename.to_s, "source_blob_id" => blob.id, "header" => header, "recovery" => stats,
        "activity" => source.fetch(:activity), "recorder_identity" => identity }.tap do |details|
        details["system_configuration"] = system.snapshot(at: started_at) if system
      end
    ensure
      points&.close unless @combined_points
      sensors&.close unless @combined_sensors
    end

    def recorder_key
      if @flight_import.device_id.present?
        FdrIdentity::DeviceId.normalize(@flight_import.device_id)
      else
        # Binary headers do not identify the recorder. Never deduplicate unrelated devices by boot alone.
        "unidentified-import/#{@flight_import.id}"
      end
    end

    def unreplayed_records(records, recording)
      sequences = records.map { |record| record.fetch("sequence") }
      existing = [ TrackPoint, SensorSample ].flat_map do |model|
        model.where(fdr_recording_id: recording.id, fdr_sequence: sequences).pluck(:fdr_sequence)
      end.to_set
      records.select { |record| !existing.include?(record.fetch("sequence")) }
    end

    def records_to_samples(records, origin_records: records, recording: nil, blob: nil,
      origin_us: origin_records.first&.fetch("timestamp_us", 0).to_i, recording_started_at: started_at_for(origin_records))
      points = []
      sensors = []
      records.each do |record|
        elapsed = (record.fetch("timestamp_us").to_i - origin_us) / 1_000_000.0
        recorded_at = recording_started_at ? recording_started_at + elapsed : nil
        if record["source_role"] == "central"
          # Seat carries the reference GPS and IMU. Central is a second observation
          # of both, kept beside them and never merged into the track.
          sensors << central_sample(record, recorded_at, elapsed).merge(provenance(record, recording, blob))
          next
        end
        case record["type"]
        when "gps_pvt"
          points << provenance(record, recording, blob).merge(
            recorded_at:,
            elapsed_seconds: elapsed,
            lat: record["latitude_deg_e7"].to_f / 10_000_000,
            lon: record["longitude_deg_e7"].to_f / 10_000_000,
            altitude_m: record["height_msl_mm"].to_f / 1_000,
            vel_n_mps: record["velocity_north_mm_s"].to_f / 1_000,
            vel_e_mps: record["velocity_east_mm_s"].to_f / 1_000,
            vel_d_mps: record["velocity_down_mm_s"].to_f / 1_000,
            horizontal_accuracy_m: record["horizontal_accuracy_mm"].to_f / 1_000,
            vertical_accuracy_m: record["vertical_accuracy_mm"].to_f / 1_000,
            speed_accuracy_mps: record["speed_accuracy_mm_s"].to_f / 1_000,
            heading_deg: record["heading_motion_deg_e5"].to_f / 100_000,
            course_accuracy_deg: record["heading_accuracy_deg_e5"].to_f / 100_000,
            gps_fix: record["fix_type"],
            gps_flags: record["gps_flags"],
            satellite_count: record["satellites"]
          )
        when "imu"
          sample = sensor_sample("IMU:#{record['sensor']}", record, recorded_at, elapsed, %w[accuracy frame_id coordinate_frame x y z w]).merge(provenance(record, recording, blob))
          profile = imu_mount_profile_for(recorded_at)
          sample[:readings]["mount_profile"] = profile if profile
          zero = imu_installation_for(recorded_at)&.assembly&.imu_zero_at(recorded_at) if profile
          sample[:readings]["mount_zero"] = zero if zero
          sensors << sample
        when "airspeed"
          sensors << sensor_sample("AIRSPEED", record, recorded_at, elapsed,
            %w[sensor_pressure_pa differential_pressure_pa temperature_c airspeed_m_s]).merge(provenance(record, recording, blob))
        when "airspeed_diagnostic"
          keys = %w[diagnostic_version failure_reason_id failure_reason phase i2c_error sensor_status received_bytes
            bus_levels state_flags raw_hex last_successful_status attempt_duration_us measurement_attempts
            accepted_samples initialization_attempts failure_timestamp_us zero_pressure_pa accepted_temperature_c read_error payload_size] +
            Decoder::AIRSPEED_FAILURE_NAMES.drop(1).map { |name| "#{name}_count" }
          sensors << sensor_sample("AIRSPEED_DIAGNOSTIC", record, recorded_at, elapsed, keys).merge(provenance(record, recording, blob))
        when "system_event"
          sensors << sensor_sample("SYSTEM_EVENT", record, recorded_at, elapsed, %w[code severity text]).merge(provenance(record, recording, blob))
        when "marker"
          sensors << sensor_sample("MARKER", record, recorded_at, elapsed, %w[marker_id source_system source_component]).merge(provenance(record, recording, blob))
        end
      end
      [ points, sensors ]
    end

    def sensor_sample(type, record, recorded_at, elapsed, keys)
      {
        sensor_type: type,
        recorded_at:,
        elapsed_seconds: elapsed,
        readings: record.slice(*keys, *SOURCE_KEYS)
      }
    end

    # Which module of a distributed system observed the sample.
    SOURCE_KEYS = %w[source_role source_device_id clock_uncertainty_us].freeze
    CENTRAL_KEYS = {
      "gps_pvt" => %w[latitude_deg_e7 longitude_deg_e7 height_msl_mm velocity_north_mm_s velocity_east_mm_s
        velocity_down_mm_s horizontal_accuracy_mm vertical_accuracy_mm fix_type satellites],
      "imu" => %w[accuracy frame_id coordinate_frame x y z w],
      "system_event" => %w[code severity text],
      "marker" => %w[marker_id source_system source_component]
    }.freeze

    def central_sample(record, recorded_at, elapsed)
      type = record.fetch("type")
      name = type == "imu" ? "IMU:#{record['sensor']}" : type.upcase
      sensor_sample("CENTRAL:#{name}", record, recorded_at, elapsed, CENTRAL_KEYS.fetch(type, %w[raw_hex payload_size]))
    end

    def imu_mount_profile_for(recorded_at)
      return unless recorded_at && @flight_import.device_id.present?
      imu_installation_for(recorded_at)&.assembly&.imu_mount_profile_at(recorded_at) || Imu::Mount::NATIVE
    end

    def imu_installation_for(recorded_at)
      # Fetch installation history once; large imports must not query per sample.
      @imu_mount_installations ||= begin
        controller = EmbeddedController.find_by(device_id: @flight_import.device_id)
        controller&.part&.part_installations&.includes(:assembly)&.recent&.to_a || []
      end
      @imu_mount_installations.find { |row| row.installed_at <= recorded_at && (!row.removed_at || row.removed_at > recorded_at) }
    end

    def provenance(record, recording, blob)
      return {} unless recording

      { fdr_recording_id: recording.id, fdr_sequence: record.fetch("sequence"),
        fdr_timestamp_us: record.fetch("timestamp_us"), source_blob_id: blob.id }
    end

    def started_at_for(records)
      RecordingClock.new(records).started_at
    end
  end
end
