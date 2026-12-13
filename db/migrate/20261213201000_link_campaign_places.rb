# Matches the locations already typed with the suggestions of the campaign form. An unavailable
# service never blocks a deployment: those campaigns keep the search by name.
class LinkCampaignPlaces < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    FlightOperation.reset_column_information
    Weather::PlaceLinker.new(output: ->(line) { say line, true }).call
  end

  def down; end
end
