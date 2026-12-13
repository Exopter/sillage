# A phone that receives notifications. It belongs to one sign-in: signing out removes it.
class PushDevice < ApplicationRecord
  TOKEN = /\AExpo(nent)?PushToken\[[^\[\]\s]{1,200}\]\z/

  belongs_to :app_token
  has_one :user, through: :app_token

  validates :token, format: { with: TOKEN }, uniqueness: true
  validates :platform, inclusion: { in: %w[ios android] }

  # The phone keeps its token when another account signs in on it: the last sign-in has it.
  def self.register!(app_token:, token:, platform:)
    transaction do
      where(token:).where.not(app_token:).delete_all
      find_or_initialize_by(app_token:).update!(token:, platform:)
    end
  end
end
