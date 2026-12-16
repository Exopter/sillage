class FlightFolder < ApplicationRecord
  VISIBILITIES = %w[private public shared].freeze
  COLORS = %w[field sky aqua amber violet graphite].freeze
  belongs_to :user, optional: true
  validates :user, presence: true, unless: :flight_operation_id?
  belongs_to :flight_operation, optional: true
  has_many :flights, foreign_key: :folder_id, inverse_of: :folder, dependent: :nullify
  has_many :memberships, class_name: "FlightFolderMembership", dependent: :destroy, inverse_of: :flight_folder
  has_many :members, through: :memberships, source: :user

  normalizes :name, with: ->(name) { name.to_s.strip }
  validates :name, presence: true, length: { maximum: 100 }
  validates :name, uniqueness: { scope: :user_id, case_sensitive: false }, unless: :flight_operation_id?
  validates :visibility, inclusion: { in: VISIBILITIES }
  validates :color, inclusion: { in: COLORS }

  scope :personal, -> { where(flight_operation_id: nil) }
  scope :ordered, -> { order(Arel.sql("LOWER(flight_folders.name)"), :id) }
  scope :visible_to, ->(user) {
    next none unless user

    added = FlightFolderMembership.where(user_id: user.id).select(:flight_folder_id)
    scope = where(user_id: user.id).or(where(visibility: "shared", id: added))
    scope = scope.or(where(visibility: "public")) if user.sees_public_flights?
    scope.personal.or(where(flight_operation_id: FlightOperation.followed_by(user).select(:id)))
  }
  scope :contributable_to, ->(user) {
    user ? where(user_id: user.id).or(where(visibility: %w[public shared], id: FlightFolderMembership.where(user_id: user.id).select(:flight_folder_id))).personal : none
  }

  def owned_by?(person)
    person.present? && user_id == person.id
  end

  def visible_to?(person)
    return person.present? && FlightOperationFollower.exists?(flight_operation_id:, user_id: person.id) if flight_operation_id?

    person.present? && (owned_by?(person) || (visibility == "public" && person.sees_public_flights?) || (visibility == "shared" && member?(person)))
  end

  # The creator and the members added to a folder rename, recolor, share and delete it. Viewing a
  # public folder without being added to it does not give these rights.
  def manageable_by?(person)
    contributable_by?(person)
  end

  def contributable_by?(person)
    return false if flight_operation_id?

    owned_by?(person) || (person.present? && visibility != "private" && member?(person))
  end

  private

  def member?(person)
    memberships.loaded? ? memberships.any? { |membership| membership.user_id == person.id } : memberships.exists?(user_id: person.id)
  end
end
