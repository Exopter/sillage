class FirmwareCheckIn
  STATES = %w[ready power receiving pending confirmed rollback failed].freeze

  def self.status_label(report)
    return "Waiting for a maintenance connection" if report.empty?
    state = {
      "ready" => "Ready for maintenance", "power" => "Waiting for service power", "pending" => "Running self-test",
      "confirmed" => "Update confirmed", "rollback" => "Previous firmware restored", "receiving" => "Receiving image",
      "failed" => "Transfer failed"
    }.fetch(report["state"], "Waiting for a maintenance connection")
    percent = "#{report['percent']}%" if report["state"] == "receiving" && report["percent"]
    [ state, percent, report["transport"]&.upcase ].compact.join(" · ")
  end

  def self.call(recorder, payload)
    report = payload["ota"]
    model = payload["model"]
    version = payload["firmware"]
    revision = FirmwarePublication::REVISIONS[model]
    unless report.is_a?(Hash) && revision && report["revision"] == revision && FirmwareCatalog.version(version) &&
        STATES.include?(report["state"]) && %w[usb wifi].include?(report["transport"]) &&
        (report["target"] == "" || FirmwareCatalog.version(report["target"]))
      raise ArgumentError, "Invalid firmware status"
    end
    publication = FirmwarePublication.find_by(model:, revision:, active: true)
    observed = report.slice("state", "target", "revision", "transport").merge("model" => model,
      "version" => version, "sent_at" => payload.fetch("sent_at").to_i, "observed_at" => Time.current.to_i)
    size, received = report.values_at("size", "received")
    if size.is_a?(Integer) && size.between?(1, FirmwareCatalog::MAX_IMAGE_SIZE) && received.is_a?(Integer) && received.between?(0, size)
      observed["percent"] = received * 100 / size
    end
    if observed["state"] == "confirmed" && observed["target"] != version
      raise ArgumentError, "Unconfirmed firmware version"
    end
    recorder.with_lock do
      before = recorder.firmware_update
      return if before["sent_at"].to_i > observed["sent_at"]
      if %w[confirmed rollback].include?(observed["state"]) &&
          before.values_at("state", "target", "version") != observed.values_at("state", "target", "version")
        recorder.record_activity!("firmware_#{observed['state']}", source: report["transport"], details: observed)
      end
      recorder.update!(firmware_update: observed, last_identified_at: Time.current,
        last_seen_firmware: version, device_model: model)
    end
    return unless publication && report["powered"] == true && %w[ready confirmed rollback failed].include?(report["state"])
    return if %w[rollback failed].include?(report["state"]) && publication.version == report["target"]
    publication if (FirmwareCatalog.version(publication.version) <=> FirmwareCatalog.version(version)).positive?
  end
end
