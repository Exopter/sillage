# One role of an operation, held by a Sillage user or by someone without an account.
class FlightOperationCrewMember < ApplicationRecord
  # Keys of the mobile app log.
  ROLES = {
    "chiefPilot" => "Chief pilot",
    "pilot" => "Exowing pilot",
    "flightOperator" => "Flight operator",
    "rigger" => "Parachute check",
    "maintenance" => "Wing maintenance",
    "heliPilot" => "Helicopter pilot",
    "groundOperator" => "Ground operator"
  }.freeze
  REQUIRED_ROLES = (ROLES.keys - %w[heliPilot groundOperator]).freeze

  belongs_to :flight_operation, inverse_of: :crew_members
  belongs_to :user, optional: true

  normalizes :name, with: ->(name) { name.to_s.squish }
  before_validation :link_user, if: :will_save_change_to_name?

  validates :role, inclusion: { in: ROLES.keys }, uniqueness: { scope: :flight_operation_id }
  validates :name, presence: true, length: { maximum: 100 }

  private

  # The name is what gets signed; the account follows when exactly one person has that name.
  def link_user
    matches = User.available_as_pilot.where("lower(concat_ws(' ', first_name, last_name)) = ?", name.downcase).limit(2).to_a
    self.user = matches.one? ? matches.first : nil
  end
end
