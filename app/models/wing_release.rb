# The wing released for service by maintenance. Used up by one flight.
class WingRelease < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :wing_releases
  belongs_to :assembly, optional: true
  belongs_to :recorded_by, class_name: "User", optional: true

  before_validation(on: :create) { self.assembly ||= flight_operation&.aircraft&.installed_wing(at: released_at) }
  after_create :apply_to_wing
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

  def apply_to_wing
    return unless assembly && valid_at?(Time.current)

    assembly.with_lock do
      next unless assembly.releasable? && assembly.release_blockers.empty?
      next if assembly.wing_returns.where("returned_at >= ?", released_at).exists?
      next if assembly.wing_releases.where("released_at > ?", released_at).exists?

      assembly.apply_release!(self)
    end
  end
end
