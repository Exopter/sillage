class UserCertification < ApplicationRecord
  CATALOG = {
    "parachute_verificator" => "Parachute Verificator",
    "test_pilot" => "Test Pilot",
    "operator" => "Operator",
    "exowing_verificator" => "Exowing Verificator",
    "exowing_engineer" => "Exowing Engineer",
    "onboard_systems_engineer" => "Onboard Systems Engineer"
  }.freeze

  belongs_to :user
  belongs_to :granted_by, class_name: "User"
  belongs_to :revoked_by, class_name: "User", optional: true

  scope :active, -> { where(revoked_at: nil) }
  validates :code, inclusion: { in: CATALOG.keys }
  validate :admin_grant, on: :create
  validate :admin_revocation, on: :update

  def label
    CATALOG.fetch(code)
  end

  def revoke!(actor)
    with_lock do
      update!(revoked_by: actor, revoked_at: Time.current) unless revoked_at
    end
  end

  private

  def admin_grant
    errors.add(:granted_by, "must be an active admin") unless granted_by&.admin? && !granted_by.disabled?
    errors.add(:base, "New certifications must be active") if revoked_at || revoked_by
  end

  def admin_revocation
    if revoked_at_in_database || will_save_change_to_user_id? || will_save_change_to_code? || will_save_change_to_granted_by_id?
      errors.add(:base, "The original grant cannot be changed")
    end
    errors.add(:revoked_by, "must be an active admin") unless revoked_at && revoked_by&.admin? && !revoked_by.disabled?
  end
end
