class ScopeWingServiceToAircraft < ActiveRecord::Migration[8.1]
  def up
    add_reference :wing_releases, :aircraft, foreign_key: true
    add_reference :wing_returns, :aircraft, foreign_key: true
    add_column :wing_releases, :configuration_digest, :string
    change_column_null :wing_returns, :assembly_id, true

    # Preserve the original assembly references for audit. Historical signatures
    # have no signed fleet configuration and cannot authorize a new flight.
    execute <<~SQL
      UPDATE wing_releases r SET aircraft_id = o.aircraft_id
      FROM flight_operations o WHERE o.id = r.flight_operation_id
    SQL
    execute <<~SQL
      UPDATE wing_returns r SET aircraft_id = f.aircraft_id
      FROM flights f WHERE f.id = r.flight_id
    SQL
    execute <<~SQL
      UPDATE wing_returns r SET aircraft_id = (
        SELECT i.aircraft_id FROM installations i
        WHERE i.installable_type = 'Assembly' AND i.installable_id = r.assembly_id
          AND i.installed_at <= r.returned_at AND (i.removed_at IS NULL OR i.removed_at > r.returned_at)
      ) WHERE r.aircraft_id IS NULL
    SQL
  end
end
