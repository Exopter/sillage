class AddPlaceToFlightOperations < ActiveRecord::Migration[8.1]
  def change
    add_column :flight_operations, :place_name, :string
    add_column :flight_operations, :latitude, :float
    add_column :flight_operations, :longitude, :float
    add_check_constraint :flight_operations, "num_nulls(place_name, latitude, longitude) IN (0, 3)", name: "flight_operations_place"
  end
end
