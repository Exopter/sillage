# One role of an operation, held by a Sillage user or by someone without an account.
class FlightOperationCrewMember < ApplicationRecord
  # Keep the mobile log keys and the original labels for historical flight snapshots.
  MULTIPLE = %w[flightOperator pilot].freeze
  SIGNERS = { "pilot" => "Pilot", "flightOperator" => "Operator", "maintenance" => "Engineer" }.freeze
  REQUIREMENTS = {
    "pilot" => %w[test_pilot],
    "flightOperator" => %w[operator],
    "maintenance" => %w[exowing_engineer exowing_verificator],
    "onboardSystems" => %w[onboard_systems_engineer]
  }.freeze
  # Certified accounts that sign nothing and never hold back a campaign.
  SPECIALISTS = { "onboardSystems" => "Onboard systems engineer" }.freeze
  CERTIFIED = SIGNERS.merge(SPECIALISTS).freeze
  # Typed names. An account is not required, but one with that name follows the campaign and opens the Display.
  OPTIONAL = { "heliPilot" => "Helicopter pilot", "groundOperator" => "Ground operator" }.freeze
  ROLES = CERTIFIED.merge(OPTIONAL).freeze
  # What the offline log of the app carries. Specialists stay out: an older app would erase them.
  LOG_ROLES = SIGNERS.merge(OPTIONAL).merge("chiefPilot" => "Chief pilot", "rigger" => "Parachute check").freeze
  ALL_ROLES = ROLES.merge(LOG_ROLES).freeze
  LEGACY_OWNERS = { "chiefPilot" => "flightOperator", "rigger" => "maintenance" }.freeze

  def self.owner(role)
    LEGACY_OWNERS.fetch(role, role)
  end

  belongs_to :flight_operation, inverse_of: :crew_members
  belongs_to :user, optional: true

  normalizes :name, with: ->(name) { name.to_s.squish }
  before_validation :link_user, if: -> { will_save_change_to_name? || will_save_change_to_role? }
  validate :eligible_assignment, if: :assignment_changed?

  validates :role, inclusion: { in: ALL_ROLES.keys }
  validates :role, uniqueness: { scope: :flight_operation_id }, unless: -> { MULTIPLE.include?(role) }
  validates :user_id, uniqueness: { scope: [ :flight_operation_id, :role ] }, if: -> { MULTIPLE.include?(role) }
  validates :name, presence: true, length: { maximum: 100 }

  def self.eligible?(account, role)
    account&.active_for_authentication? && account.operations_access? &&
      REQUIREMENTS.fetch(role, []).all? { |code| account.certified?(code) }
  end

  def qualified?
    CERTIFIED.key?(role) && self.class.eligible?(user, role)
  end

  # The role is held by an account that may use it now.
  def active_holder?
    ROLES.key?(role) && self.class.eligible?(user, role)
  end

  # The mobile snapshot polls frequently. Only load names and ids, keeping ambiguous names out.
  def self.eligible_pilot_options
    accounts = User.available_as_pilot
    unique = accounts.group("lower(concat_ws(' ', first_name, last_name))").having("COUNT(*) = 1").select("MIN(users.id)")
    accounts.where(id: unique, role: %w[admin operator]).where.not(invitation_accepted_at: nil).where.not(password_digest: [ nil, "" ]).joins(:active_certifications)
      .where(user_certifications: { code: "test_pilot" }).order(:first_name, :last_name)
      .select(:id, :first_name, :last_name).filter_map do |person|
        name = person.full_name
        { id: person.id, name: } if name.present? && name.size <= 100
      end
  end

  def self.suggested_accounts
    accounts = User.available_as_pilot.includes(:active_certifications, :avatar_attachment).order(:first_name, :last_name)
    unique = accounts.group_by { |account| account.full_name&.downcase }.filter_map do |name, matches|
      matches.first if name.present? && name.length <= 100 && matches.one?
    end
    CERTIFIED.keys.index_with { |role| unique.select { |account| eligible?(account, role) } }
  end

  # Crew is chosen and signs by name: certified accounts without one never appear in the list.
  def self.unnamed_accounts
    User.available_as_pilot.includes(:active_certifications).order(:email_address)
      .select { |account| account.full_name.blank? && CERTIFIED.keys.any? { |role| eligible?(account, role) } }
  end

  private

  def assignment_changed?
    CERTIFIED.key?(role) && (will_save_change_to_user_id? || will_save_change_to_name? || will_save_change_to_role?)
  end

  def eligible_assignment
    errors.add(:base, "Select a certified account for #{CERTIFIED.fetch(role)}.") unless qualified?
  end

  # The name is what gets signed; the account follows when exactly one person has that name.
  def link_user
    matches = User.available_as_pilot.where("lower(concat_ws(' ', first_name, last_name)) = ?", name.downcase).limit(2).to_a
    self.user = matches.one? ? matches.first : nil
    self.name = user.full_name if user && MULTIPLE.include?(role)
  end
end
