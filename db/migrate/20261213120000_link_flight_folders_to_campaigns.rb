class LinkFlightFoldersToCampaigns < ActiveRecord::Migration[8.1]
  def change
    add_reference :flight_folders, :flight_operation, index: { unique: true }, foreign_key: { on_delete: :nullify }
  end
end
