class MakeLegacyEmergencyVersionOptional < ActiveRecord::Migration[8.1]
  def up
    change_column_null :test_flights, :emergency_version, true
  end

  def down
    change_column_null :test_flights, :emergency_version, false, ""
  end
end
