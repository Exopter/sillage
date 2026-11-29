require "base64"

# Builds firmware images and the release.json that tools/sign_firmware.py
# (flight-data-recorder) writes for them. The signature is 64 arbitrary
# bytes: Sillage stores it, the recorder verifies it.
module FirmwareReleaseFiles
  def firmware_image(version = "0.5.0", size: 4_096)
    "EXOFWID1#{version}".b.ljust(size, "\xA5".b)
  end

  def firmware_manifest(image, version: "0.5.0", **overrides)
    {
      "version" => version,
      "size" => image.bytesize,
      "sha256" => Digest::SHA256.hexdigest(image),
      "signature" => Base64.urlsafe_encode64(Digest::SHA512.digest(image), padding: false)
    }.merge(overrides.transform_keys(&:to_s)).to_json
  end

  def firmware_upload(content, filename, content_type)
    file = Tempfile.new([ File.basename(filename, ".*"), File.extname(filename) ], binmode: true)
    file.write(content)
    file.rewind
    Rack::Test::UploadedFile.new(file.path, content_type, true, original_filename: filename)
  end

  def publish_firmware!(version = "0.5.0", model: "lite", notes: "", image: firmware_image(version), released_at: nil)
    release = FirmwareRelease.from_manifest(manifest: firmware_manifest(image, version:), image: StringIO.new(image),
      model:, notes:, published_by: users(:julien))
    assert release.publish, release.errors.full_messages.to_sentence
    release.update!(released_at:) if released_at
    release
  end
end
