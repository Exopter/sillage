class PublishChecklistVersions < ActiveRecord::Migration[8.1]
  def up
    add_column :checklist_versions, :published_at, :datetime
    add_column :checklist_versions, :version_label, :string
    add_column :checklist_versions, :base_label, :string
    add_column :checklist_versions, :lock_version, :integer, null: false, default: 0

    execute <<~SQL
      UPDATE checklist_versions SET published_at = created_at, version_label = 'Revision ' || id
    SQL
    add_index :checklist_versions, :version_label, unique: true
    add_index :checklist_versions, "(1)", unique: true, where: "published_at IS NULL", name: "one_checklist_draft"
    add_check_constraint :checklist_versions, "(published_at IS NULL) = (version_label IS NULL)", name: "checklist_publication_label"
  end

  def down
    raise ActiveRecord::IrreversibleMigration if select_value("SELECT 1 FROM checklist_versions WHERE base_label IS NOT NULL LIMIT 1")

    remove_check_constraint :checklist_versions, name: "checklist_publication_label"
    remove_index :checklist_versions, name: "one_checklist_draft"
    remove_columns :checklist_versions, :published_at, :version_label, :base_label, :lock_version
  end
end
