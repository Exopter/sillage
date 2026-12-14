class MoveTypeToFleet < ActiveRecord::Migration[8.1]
  def up
    add_column :aircraft, :aircraft_type, :string, null: false, default: "Other"
    execute <<~SQL
      UPDATE aircraft SET aircraft_type = 'Exowing'
      WHERE id IN (
        SELECT i.aircraft_id FROM installations i
        JOIN assemblies a ON i.installable_type = 'Assembly' AND i.installable_id = a.id
        WHERE i.removed_at IS NULL AND a.assembly_type = 'Exowing'
        UNION SELECT aircraft_id FROM wing_returns
        UNION SELECT aircraft_id FROM wing_releases
      )
    SQL
    if select_value("SELECT 1 FROM assemblies WHERE (assembly_type IS NOT DISTINCT FROM 'ExoFDR') <> (fdr_functional_configuration_id IS NOT NULL) LIMIT 1")
      raise ActiveRecord::MigrationError, "Check mismatched ExoFDR configuration before migrating"
    end

    remove_check_constraint :assemblies, name: "assemblies_exofdr_identity"
    add_check_constraint :assemblies, <<~SQL.squish, name: "assemblies_exofdr_identity"
      COALESCE((fdr_functional_configuration_id IS NULL AND fdr_component_type IS NULL AND assembly_method IS NULL) OR
      (fdr_functional_configuration_id IS NOT NULL AND serial_number IS NOT NULL AND name = serial_number AND
       ((fdr_component_type IS NULL AND assembly_method IN ('PERF', 'PCB')) OR
        (fdr_component_type = 'SYSTEMS' AND assembly_method IS NULL) OR
        (fdr_component_type IN ('SEAT', 'CENTRAL', 'AIRSPEED', 'DISPLAY', 'PACK', 'LITE') AND assembly_method = 'PCB'))), FALSE)
    SQL
    remove_column :assemblies, :assembly_type
  end
end
