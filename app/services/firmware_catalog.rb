class FirmwareCatalog
  MODELS = %w[lite v2-seat v2-central v2-airspeed v2-display].freeze
  VERSION = /\A(?:0|[1-9]\d{0,2})(?:\.(?:0|[1-9]\d{0,2})){2}\z/
  DIGEST = /\A[0-9a-f]{64}\z/
  MAX_IMAGE_SIZE = 3.megabytes
  class InvalidRelease < StandardError; end

  def self.version(value)
    return unless value.is_a?(String) && VERSION.match?(value)
    parts = value.split(".").map(&:to_i)
    parts if parts.max <= 255
  end

  def initialize(directory = Rails.configuration.x.firmware_directory)
    @directory = Pathname(directory)
  end

  def image(model, digest)
    return unless MODELS.include?(model) && digest.is_a?(String) && DIGEST.match?(digest)
    path = @directory.join(model, "#{digest}.bin")
    path if path.file?
  end

  # Serve the bytes bound to this ticket even if an operator replaces a file
  # between the catalog lookup and the download.
  def download(model, digest)
    path = image(model, digest)
    return unless path && path.size.between?(1, MAX_IMAGE_SIZE)
    bytes = File.binread(path, MAX_IMAGE_SIZE + 1)
    bytes if bytes.bytesize <= MAX_IMAGE_SIZE && Digest::SHA256.hexdigest(bytes) == digest
  rescue Errno::ENOENT
    nil
  end

  def latest(model, current)
    versions = @directory.join(model).glob("*.json").filter_map { |p| self.class.version(p.basename(".json").to_s) }
    newest = versions.max
    return unless newest && (newest <=> current).positive?

    version = newest.join(".")
    record = JSON.parse(@directory.join(model, "#{version}.json").read)
    raise InvalidRelease unless record.is_a?(Hash)
    path = image(model, record["sha256"])
    unless path && record["version"] == version && record["size"].is_a?(Integer) &&
        record["size"].between?(1, MAX_IMAGE_SIZE) && path.size == record["size"] &&
        record["signature"].is_a?(String) && /\A[A-Za-z0-9_-]{86}\z/.match?(record["signature"]) &&
        record["notes"].is_a?(String) && record["released_at"].is_a?(String)
      raise InvalidRelease
    end
    Time.iso8601(record.fetch("released_at"))
    record.slice("version", "size", "sha256", "signature", "notes", "released_at")
  rescue JSON::ParserError, ArgumentError, Errno::ENOENT
    raise InvalidRelease
  end
end
