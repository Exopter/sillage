module Signal
  # The same immutable tuple appears on radio and in the CRC-protected SD header.
  class SegmentMatch
    def self.flight_id(import, headers)
      device = import.device_id
      return unless device.present? && headers.any? && headers.all? { |h| h["device_id"] == device && h["segment_index"] }

      keys = headers.map { |h| "#{h.fetch("boot_id")}:#{h.fetch("segment_index")}" }.uniq
      streams = SignalSession.where("station_metadata ->> 'recorder_device_id' = ?", device)
        .where("jsonb_exists_any(station_metadata::jsonb -> 'segments', ARRAY[?]::text[])", keys)
      rows = streams.pluck(:flight_id, :station_metadata)
      ids = rows.map(&:first).uniq
      return unless ids.one? && ids.first && (keys - rows.flat_map { |_, metadata| metadata.fetch("segments") }).empty?

      Flight.visible_to(import.user).where(id: ids.first).pick(:id)
    end
  end
end
