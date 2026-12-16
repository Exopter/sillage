class AddCampaignReferences < ActiveRecord::Migration[8.1]
  def up
    add_column :aircraft, :wing_number, :integer
    add_index :aircraft, :wing_number, unique: true
    add_column :flight_operations, :environment, :string, null: false, default: "sky"
    add_column :flight_operations, :reference, :string
    add_index :flight_operations, :reference, unique: true
    add_check_constraint :flight_operations, "environment IN ('sky', 'tunnel')", name: "campaign_environment"

    execute <<~SQL
      UPDATE aircraft SET wing_number = substring(registration from 'SN_([0-9]+)$')::integer
      WHERE aircraft_type = 'Exowing' AND registration ~ 'SN_[0-9]+$';

      WITH remaining AS (
        SELECT id, row_number() OVER (ORDER BY id) AS position
        FROM aircraft WHERE aircraft_type = 'Exowing' AND wing_number IS NULL
      )
      UPDATE aircraft a SET wing_number = (SELECT coalesce(max(wing_number), 0) FROM aircraft) + remaining.position
      FROM remaining WHERE a.id = remaining.id;

      INSERT INTO identifier_sequences (name, last_value, created_at, updated_at)
      SELECT 'wing_number', max(wing_number), now(), now() FROM aircraft HAVING max(wing_number) IS NOT NULL;

      WITH numbered AS (
        SELECT c.id, a.wing_number, row_number() OVER (PARTITION BY c.aircraft_id ORDER BY c.created_at, c.id) AS position
        FROM flight_operations c JOIN aircraft a ON a.id = c.aircraft_id WHERE a.wing_number IS NOT NULL
      )
      UPDATE flight_operations c SET reference = 'E' || lpad(wing_number::text, greatest(3, length(wing_number::text)), '0')
        || '-S' || lpad(position::text, greatest(2, length(position::text)), '0')
      FROM numbered WHERE c.id = numbered.id;

      INSERT INTO identifier_sequences (name, last_value, created_at, updated_at)
      SELECT 'campaign/sky/' || aircraft_id, count(*), now(), now()
      FROM flight_operations WHERE reference IS NOT NULL GROUP BY aircraft_id;
    SQL
  end
end
