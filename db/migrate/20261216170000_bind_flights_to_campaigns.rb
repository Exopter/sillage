class BindFlightsToCampaigns < ActiveRecord::Migration[8.1]
  def up
    change_column_null :flight_folders, :user_id, true
    add_column :flights, :campaign_number, :integer
    execute <<~SQL
      INSERT INTO flight_folders (flight_operation_id, name, created_at, updated_at)
      SELECT id, left(name, 100), now(), now() FROM flight_operations
      ON CONFLICT (flight_operation_id) DO NOTHING;

      UPDATE flight_folders SET user_id = NULL, name = left(c.name, 100), visibility = 'private'
      FROM flight_operations c WHERE flight_folders.flight_operation_id = c.id;

      WITH numbered AS (
        SELECT id, row_number() OVER (PARTITION BY flight_operation_id ORDER BY created_at, id) AS position
        FROM flights WHERE flight_operation_id IS NOT NULL
      )
      UPDATE flights f SET folder_id = folder.id, campaign_number = numbered.position
      FROM numbered, flight_folders folder
      WHERE f.id = numbered.id AND f.flight_operation_id = folder.flight_operation_id;

      INSERT INTO identifier_sequences (name, last_value, created_at, updated_at)
      SELECT 'campaign_flight/' || flight_operation_id, max(campaign_number), now(), now()
      FROM flights WHERE flight_operation_id IS NOT NULL GROUP BY flight_operation_id
      ON CONFLICT (name) DO UPDATE SET last_value = greatest(identifier_sequences.last_value, excluded.last_value);
    SQL
    add_check_constraint :flight_folders, "(user_id IS NULL) = (flight_operation_id IS NOT NULL)", name: "folder_owner"
    add_check_constraint :flights, <<~SQL.squish, name: "campaign_filing"
      (flight_operation_id IS NULL AND campaign_number IS NULL) OR
      (flight_operation_id IS NOT NULL AND folder_id IS NOT NULL AND campaign_number IS NOT NULL AND campaign_number > 0)
    SQL
    add_index :flights, [ :flight_operation_id, :campaign_number ], unique: true
    # A plain composite foreign key would skip the check for an unassociated flight.
    %i[flight_folders flights].each do |table|
      add_column table, :campaign_key, :virtual, type: :bigint, as: "COALESCE(flight_operation_id, 0)", stored: true
    end
    add_index :flight_folders, [ :id, :campaign_key ], unique: true
    add_foreign_key :flights, :flight_folders, column: [ :folder_id, :campaign_key ], primary_key: [ :id, :campaign_key ]
  end
end
