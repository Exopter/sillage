# One role of an operation, held by a Sillage user or by someone without an account.
class FlightOperationCrewMember < ApplicationRecord
  # Keep the mobile log keys and the original labels for historical flight snapshots.
  SIGNERS = { "pilot" => "Pilot", "flightOperator" => "Operator", "maintenance" => "Engineer" }.freeze
  REQUIREMENTS = {
    "pilot" => %w[test_pilot],
    "flightOperator" => %w[operator],
    "maintenance" => %w[exowing_engineer parachute_verificator exowing_verificator]
  }.freeze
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
  before_validation :link_user, if: -> { will_save_change_to_name? || will_save_change_to_role? }
  validate :eligible_assignment, if: :assignment_changed?

  validates :role, inclusion: { in: LOG_ROLES.keys }, uniqueness: { scope: :flight_operation_id }
  validates :name, presence: true, length: { maximum: 100 }

  def self.eligible?(account, role)
    account&.active_for_authentication? && account.operations_access? &&
      REQUIREMENTS.fetch(role).all? { |code| account.certified?(code) }
  end

  def qualified?
    SIGNERS.key?(role) && self.class.eligible?(user, role)
  end

  def self.suggested_accounts
    accounts = User.available_as_pilot.includes(:active_certifications).order(:first_name, :last_name)
    unique = accounts.group_by { |account| account.full_name&.downcase }.filter_map do |name, matches|
      matches.first if name.present? && name.length <= 100 && matches.one?
    end
    SIGNERS.keys.index_with { |role| unique.select { |account| eligible?(account, role) } }
  end

  # Crew is chosen and signs by name: certified accounts without one never appear in the list.
  def self.unnamed_accounts
    User.available_as_pilot.includes(:active_certifications).order(:email_address)
      .select { |account| account.full_name.blank? && SIGNERS.keys.any? { |role| eligible?(account, role) } }
  end

  private

  def assignment_changed?
    SIGNERS.key?(role) && (will_save_change_to_user_id? || will_save_change_to_name? || will_save_change_to_role?)
  end

  def eligible_assignment
    errors.add(:base, "Select a certified account for #{SIGNERS.fetch(role)}.") unless qualified?
  end

  # The name is what gets signed; the account follows when exactly one person has that name.
  def link_user
    return self.user = nil if OPTIONAL.key?(role)

    matches = User.available_as_pilot.where("lower(concat_ws(' ', first_name, last_name)) = ?", name.downcase).limit(2).to_a
    self.user = matches.one? ? matches.first : nil
  end
end
