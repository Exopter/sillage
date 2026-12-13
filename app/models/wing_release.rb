# The wing released for service by maintenance. Used up by one flight.
class WingRelease < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :wing_releases
  belongs_to :assembly, optional: true
  belongs_to :recorded_by, class_name: "User", optional: true

  before_validation(on: :create) { self.assembly ||= flight_operation&.wing }
  validates :uid, :signer_name, :released_at, presence: true
  validates :signer_name, :seat_setting, length: { maximum: 200 }
  validates :remarks, length: { maximum: 4_000 }
end
