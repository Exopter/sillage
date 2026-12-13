# One role of an operation, held by a Sillage user or by someone without an account.
class FlightOperationCrewMember < ApplicationRecord
  # Keep the mobile log keys and the original labels for historical flight snapshots.
  SIGNERS = { "pilot" => "Pilot", "flightOperator" => "Operator", "maintenance" => "Engineer" }.freeze
  OPTIONAL = { "heliPilot" => "Helicopter pilot", "groundOperator" => "Ground operator" }.freeze
  ROLES = SIGNERS.merge(OPTIONAL).freeze
  LOG_ROLES = ROLES.merge("chiefPilot" => "Chief pilot", "rigger" => "Parachute check").freeze
  LEGACY_OWNERS = { "chiefPilot" => "flightOperator", "rigger" => "maintenance" }.freeze

  def self.owner(role)
    LEGACY_OWNERS.fetch(role, role)
  end

  belongs_to :flight_operation, inverse_of: :crew_members
  belongs_to :user, optional: true

  normalizes :name, with: ->(name) { name.to_s.squish }
  before_validation :link_user, if: :will_save_change_to_name?

  validates :role, inclusion: { in: LOG_ROLES.keys }, uniqueness: { scope: :flight_operation_id }
  validates :name, presence: true, length: { maximum: 100 }

  def self.suggested_accounts
    accounts = User.available_as_pilot.select(:first_name, :last_name).order(:first_name, :last_name)
    accounts.group_by { |account| account.full_name&.downcase }.filter_map do |name, matches|
      matches.first if name.present? && name.length <= 100 && matches.one?
    end
  end

  private

  # The name is what gets signed; the account follows when exactly one person has that name.
  def link_user
    return self.user = nil if OPTIONAL.key?(role)

    matches = User.available_as_pilot.where("lower(concat_ws(' ', first_name, last_name)) = ?", name.downcase).limit(2).to_a
    self.user = matches.one? ? matches.first : nil
  end
end
