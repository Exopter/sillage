# Someone on the team of a campaign: reads its progress on the web and in the app, signs nothing.
class FlightOperationFollower < ApplicationRecord
  belongs_to :flight_operation, inverse_of: :followers
  belongs_to :user
  validates :user_id, uniqueness: { scope: :flight_operation_id }
end
