class FirmwarePublication < ApplicationRecord
  REVISIONS = { "v2-seat" => "E2", "v2-central" => "E1", "v2-airspeed" => "E2", "v2-display" => "E2" }.freeze
  belongs_to :publisher, class_name: "User"

  def self.publish!(model:, manifest:, image:, publisher:)
    revision = REVISIONS.fetch(model) { raise FirmwareCatalog::InvalidRelease }
    record = FirmwareCatalog.new.verify_upload!(model, manifest, image)
    transaction do
      # Serialize first publication as well as replacement when administrators publish concurrently.
      connection.execute("SELECT pg_advisory_xact_lock(187403, 1)")
      publication = find_or_initialize_by(model:, version: record.fetch("version"))
      raise FirmwareCatalog::InvalidRelease if publication.persisted? && publication.manifest != record
      FirmwareCatalog.new.store_image(model, record.fetch("sha256"), image)
      where(model:, revision:, active: true).where.not(id: publication.id).update_all(active: false)
      publication.update!(manifest: record, revision:, publisher:, active: true)
    end
  end

  def begin_frame
    [ 0x50, manifest.fetch("size") ].pack("CV") + [ manifest.fetch("sha256") ].pack("H*") +
      Base64.urlsafe_decode64(manifest.fetch("signature")) + FirmwareCatalog.version(version).pack("C3")
  end
end
