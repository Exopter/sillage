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

  def verify_upload!(model, json, bytes)
    raise InvalidRelease unless json.is_a?(String) && json.bytesize <= 16.kilobytes && bytes&.bytesize&.between?(1, MAX_IMAGE_SIZE)
    record = JSON.parse(json)
    raise InvalidRelease unless record.is_a?(Hash) && self.class.version(record["version"]) &&
      record["notes"].is_a?(String) && record["released_at"].is_a?(String) && record["size"] == bytes.bytesize
    Time.iso8601(record["released_at"])
    digest = Digest::SHA256.digest(bytes)
    raise InvalidRelease unless record["sha256"] == digest.unpack1("H*") && !bytes.include?("EXOV2_PRIVATE_USB_IMAGE")
    pem = @directory.join("release-public.pem")
    key = if ENV["FDR_OTA_PUBLIC_KEY"].present?
      Base64.urlsafe_decode64(ENV.fetch("FDR_OTA_PUBLIC_KEY"))
    elsif pem.file?
      der = OpenSSL::PKey.read(pem.binread).public_to_der
      der.byteslice(-32, 32) if der.bytesize == 44 && der.start_with?([ "302a300506032b6570032100" ].pack("H*"))
    end
    raise InvalidRelease unless key&.bytesize == 32 && bytes.include?(key)
    verifier = OpenSSL::PKey.read([ "302a300506032b6570032100" ].pack("H*") + key)
    raise InvalidRelease unless verifier.verify(nil, Base64.urlsafe_decode64(record.fetch("signature")), digest)

    # Match the checksum-bearing identity embedded by ExoFdrOta, including the stable-release byte.
    identities = bytes.enum_for(:scan, /EXOFWID1/n).filter_map do
      data = bytes.byteslice(Regexp.last_match.begin(0), 32)
      next unless data.bytesize == 32
      hash = data.byteslice(0, 28).each_byte.reduce(2166136261) { |h, b| ((h ^ b) * 16777619) & 0xffffffff }
      data if hash == data.byteslice(28, 4).unpack1("V")
    end
    expected = "EXOFWID1" + [ model ].pack("a12") + self.class.version(record["version"]).pack("C3") + [ 0 ].pack("C") * 5
    raise InvalidRelease unless identities.size == 1 && identities.first.start_with?(expected)
    record.slice("version", "size", "sha256", "signature", "notes", "released_at")
  rescue JSON::ParserError, ArgumentError, KeyError, TypeError, OpenSSL::OpenSSLError
    raise InvalidRelease
  end

  def store_image(model, digest, bytes)
    folder = @directory.join(model)
    FileUtils.mkdir_p(folder)
    File.atomic_write(folder.join("#{digest}.bin")) { |file| file.binmode.write(bytes) }
  end

  def latest(model, current)
    if FirmwarePublication.exists?(model:)
      published = FirmwarePublication.find_by(model:, active: true)
      return published.manifest if published && (self.class.version(published.version) <=> current).positive?
      return
    end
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
