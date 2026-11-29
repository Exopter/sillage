# A recorder firmware image signed with the Exopter release key by
# tools/sign_firmware.py (flight-data-recorder). Sillage stores the image and
# the signing record; the app checks size and SHA-256 after download and the
# recorder checks the Ed25519 signature over the digest before booting it.
class FirmwareRelease < ApplicationRecord
  MODELS = %w[lite].freeze
  # One OTA slot of the Lite partition table (app0 and app1, 3 MiB each).
  MAX_BYTE_SIZE = 3 * 1024 * 1024
  VERSION_PATTERN = /\A(\d{1,3})\.(\d{1,3})\.(\d{1,3})\z/
  SHA256_PATTERN = /\A[0-9a-f]{64}\z/
  SIGNATURE_PATTERN = /\A[A-Za-z0-9_-]{86}\z/
  MANIFEST_KEYS = %w[version size sha256 signature].freeze
  DOWNLOAD_TTL = 15.minutes

  belongs_to :published_by, class_name: "User", optional: true
  has_one_attached :image, service: Rails.configuration.x.firmware_release_storage_service

  validates :model, inclusion: { in: MODELS }
  # A missing version is reported once, as a manifest error.
  validates :major, :minor, :patch, numericality: { only_integer: true, in: 0..255 }, allow_nil: true
  validates :byte_size, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: MAX_BYTE_SIZE }
  validates :sha256, format: { with: SHA256_PATTERN, message: "must be 64 lowercase hexadecimal digits" }
  validates :signature, format: { with: SIGNATURE_PATTERN, message: "must be a 64-byte Ed25519 signature in unpadded Base64url" }
  validates :released_at, presence: true
  validate :version_unpublished, on: :create
  validate :image_matches_manifest, on: :create

  scope :newest_first, -> { order(major: :desc, minor: :desc, patch: :desc) }

  class << self
    def parse_version(text)
      match = VERSION_PATTERN.match(text.to_s)
      return unless match

      parts = match.captures.map(&:to_i)
      parts if parts.all? { |part| part <= 255 }
    end

    def latest_for(model)
      where(model:).newest_first.first
    end

    # Builds a release from the release.json written by tools/sign_firmware.py
    # and the image it describes. Validation compares the uploaded bytes with
    # the declared size and digest.
    def from_manifest(manifest:, image:, model:, notes:, published_by:)
      fields = parse_manifest(manifest)
      major, minor, patch = parse_version(fields["version"])
      release = new(model:, major:, minor:, patch:, byte_size: fields["size"], sha256: fields["sha256"],
        signature: fields["signature"], notes: notes.to_s.strip, published_by:, released_at: Time.current)
      release.manifest_error = fields[:error] || ("Version must be major.minor.patch" unless major)
      release.uploaded_image = image
      release
    end

    private

    def parse_manifest(manifest)
      text = manifest.respond_to?(:read) ? manifest.read : manifest.to_s
      return { error: "release.json is required" } if text.blank?

      fields = JSON.parse(text)
      return { error: "release.json must be a JSON object" } unless fields.is_a?(Hash)

      missing = MANIFEST_KEYS - fields.keys
      return fields.merge(error: "release.json is missing #{missing.to_sentence}") if missing.any?
      return fields.merge(error: "release.json size must be an integer") unless fields["size"].is_a?(Integer)

      fields
    rescue JSON::ParserError
      { error: "release.json is not valid JSON" }
    end
  end

  attr_accessor :manifest_error, :uploaded_image

  def version
    [ major, minor, patch ].join(".")
  end

  def version_parts
    [ major, minor, patch ]
  end

  def filename
    "exofdr-#{model}-#{version}.bin"
  end

  def newer_than?(parts)
    (version_parts <=> parts).positive?
  end

  # Measures the upload, then attaches it under the release's file name.
  def publish
    return false unless valid?

    transaction do
      save!
      uploaded_image.rewind
      image.attach(io: uploaded_image, filename:, content_type: "application/octet-stream", identify: false)
    end
    true
  end

  private

  def version_unpublished
    return unless major && minor && patch && FirmwareRelease.exists?(model:, major:, minor:, patch:)

    errors.add(:base, "#{model.to_s.titleize} firmware #{version} is already published")
  end

  def image_matches_manifest
    errors.add(:base, manifest_error) if manifest_error
    return errors.add(:image, "is required") unless uploaded_image

    size, digest = measure(uploaded_image)
    errors.add(:image, "is #{size} bytes, release.json declares #{byte_size}") if size != byte_size
    errors.add(:image, "SHA-256 differs from release.json") if digest != sha256
  end

  def measure(io)
    io.rewind
    digest = Digest::SHA256.new
    size = 0
    while (chunk = io.read(1.megabyte))
      size += chunk.bytesize
      digest << chunk
    end
    [ size, digest.hexdigest ]
  end
end
