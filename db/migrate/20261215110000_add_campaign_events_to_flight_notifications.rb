class AddCampaignEventsToFlightNotifications < ActiveRecord::Migration[8.1]
  def change
    add_column :flight_notifications, :event, :jsonb
    add_column :flight_notifications, :dispatch_at, :datetime
    add_index :flight_notifications, :dispatch_at, where: "dispatch_at IS NOT NULL AND sent_at IS NULL"
  end
end
