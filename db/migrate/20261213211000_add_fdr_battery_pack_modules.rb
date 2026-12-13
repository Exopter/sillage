# Battery Packs are modules of a distributed FDR. A system can hold several of them.
class AddFdrBatteryPackModules < ActiveRecord::Migration[8.1]
  def up
    replace_constraints("'SEAT', 'CENTRAL', 'AIRSPEED', 'DISPLAY', 'PACK'")
    remove_index :fdr_system_memberships, name: "one_active_fdr_module_per_role"
    add_index :fdr_system_memberships, %i[system_assembly_id component_type], unique: true, name: "one_active_fdr_module_per_role",
      where: "removed_at IS NULL AND component_type <> 'PACK'"
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "Issued Battery Pack identities must retain their history." if select_value("SELECT 1 FROM assemblies WHERE fdr_component_type = 'PACK' LIMIT 1")

    remove_index :fdr_system_memberships, name: "one_active_fdr_module_per_role"
    add_index :fdr_system_memberships, %i[system_assembly_id component_type], unique: true, name: "one_active_fdr_module_per_role", where: "removed_at IS NULL"
    replace_constraints("'SEAT', 'CENTRAL', 'AIRSPEED', 'DISPLAY'")
  end

  private

  def replace_constraints(modules)
    remove_check_constraint :assemblies, name: "assemblies_exofdr_identity"
    add_check_constraint :assemblies, <<~SQL.squish, name: "assemblies_exofdr_identity"
      COALESCE(((assembly_type IS NULL OR assembly_type IN ('Parachute', 'Exowing')) AND fdr_component_type IS NULL OR
      (assembly_type = 'ExoFDR' AND fdr_functional_configuration_id IS NOT NULL AND
       serial_number IS NOT NULL AND name = serial_number AND
       ((fdr_component_type IS NULL AND assembly_method IN ('PERF', 'PCB')) OR
        (fdr_component_type = 'SYSTEMS' AND assembly_method IS NULL) OR
        (fdr_component_type IN (#{modules}, 'LITE') AND assembly_method = 'PCB')))), FALSE)
    SQL
    remove_check_constraint :fdr_system_memberships, name: "fdr_membership_module_type"
    add_check_constraint :fdr_system_memberships, "component_type IN (#{modules})", name: "fdr_membership_module_type"
  end
end
