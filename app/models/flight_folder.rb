class FlightFolder < ApplicationRecord
  # "club" is the Flight Club folder: every Flight Club member sees it, without being added one by one.
  VISIBILITIES = %w[private public shared club].freeze
  COLORS = %w[field sky aqua amber violet graphite].freeze
  belongs_to :user
  belongs_to :flight_operation, optional: true
  has_many :flights, foreign_key: :folder_id, inverse_of: :folder, dependent: :nullify
  has_many :memberships, class_name: "FlightFolderMembership", dependent: :destroy, inverse_of: :flight_folder
  has_many :members, through: :memberships, source: :user

  normalizes :name, with: ->(name) { name.to_s.strip }
  validates :name, presence: true, length: { maximum: 100 }, uniqueness: { scope: :user_id, case_sensitive: false }
  validates :visibility, inclusion: { in: VISIBILITIES }
  validates :color, inclusion: { in: COLORS }

  scope :ordered, -> { order(Arel.sql("LOWER(flight_folders.name)"), :id) }
  scope :visible_to, ->(user) {
    next none unless user

    added = FlightFolderMembership.where(user_id: user.id).select(:flight_folder_id)
    scope = where(user_id: user.id).or(where(visibility: %w[shared club], id: added))
    scope = scope.or(where(flight_operation_id: onboard_assignments(user).select(:flight_operation_id)))
    scope = scope.or(where(visibility: "public")) if user.sees_public_flights?
    user.member? || user.admin? ? scope.or(where(visibility: "club")) : scope
  }
  scope :contributable_to, ->(user) {
    user ? where(user_id: user.id).or(where(visibility: %w[public shared club], id: FlightFolderMembership.where(user_id: user.id).select(:flight_folder_id))) : none
  }

  # Assignment grants access to the campaign folder without making the engineer a folder manager.
  def self.onboard_assignments(person)
    return FlightOperationCrewMember.none unless FlightOperationCrewMember.eligible?(person, "onboardSystems")

    FlightOperationCrewMember.where(user: person, role: "onboardSystems")
  end

  def owned_by?(person)
    person.present? && user_id == person.id
  end

  def visible_to?(person)
    person.present? && (owned_by?(person) || (visibility == "public" && person.sees_public_flights?) || (visibility == "shared" && member?(person)) ||
      (visibility == "club" && (person.member? || person.admin? || member?(person))) ||
      (flight_operation_id.present? && self.class.onboard_assignments(person).exists?(flight_operation_id:)))
  end

  # The creator and the members added to a folder rename, recolor, share and delete it. Viewing a
  # public or Flight Club folder without being added to it does not give these rights.
  def manageable_by?(person)
    contributable_by?(person)
  end

  def contributable_by?(person)
    owned_by?(person) || (person.present? && visibility != "private" && member?(person))
  end

  private

  def member?(person)
    memberships.loaded? ? memberships.any? { |membership| membership.user_id == person.id } : memberships.exists?(user_id: person.id)
  end
end
