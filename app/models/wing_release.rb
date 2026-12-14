# The wing released for service by maintenance. Used up by one flight.
class WingRelease < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :wing_releases
  belongs_to :aircraft
  belongs_to :assembly, optional: true
  belongs_to :recorded_by, class_name: "User", optional: true

  # Offline logs retain historical signatures even when they no longer apply.
  attr_accessor :reviewed_revision

  before_validation :capture_aircraft, on: :create
  validate :reviewed_configuration_matches, on: :create
  validates :uid, :signer_name, :released_at, presence: true
  validates :signer_name, :seat_setting, length: { maximum: 200 }
  validates :remarks, length: { maximum: 4_000 }

  def expires_at
    released_at + 24.hours
  end

  def valid_at?(time)
    released_at <= time && time < expires_at
  end

  private

  def reviewed_configuration_matches
    return if reviewed_revision.nil?
    return if configuration_digest.present? && flight_operation.wing_revision(digest: configuration_digest) == reviewed_revision

    errors.add(:base, "Review the latest aircraft configuration before signing.")
  end

  def capture_aircraft
    self.aircraft = flight_operation&.aircraft
    self.configuration_digest = nil
    return unless aircraft&.releasable? && released_at && aircraft.release_blockers.empty?
    return if aircraft.installations.where("installed_at > ? OR removed_at > ?", released_at, released_at).exists?
    assemblies = aircraft.installed_assemblies
    return if assemblies.where("updated_at > ?", released_at).exists?
    return if PartInstallation.where(assembly_id: assemblies).where("installed_at > ? OR removed_at > ?", released_at, released_at).exists?

    self.configuration_digest = aircraft.configuration_digest
  end
end
