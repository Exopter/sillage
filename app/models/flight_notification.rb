# One notice to one person about a campaign. The key makes it unique: nobody is told the same thing twice.
class FlightNotification < ApplicationRecord
  belongs_to :user
  belongs_to :flight_operation

  validates :key, :title, :body, :expires_at, presence: true
end
