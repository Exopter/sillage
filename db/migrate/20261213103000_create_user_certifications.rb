class CreateUserCertifications < ActiveRecord::Migration[8.1]
  def change
    create_table :user_certifications do |t|
      t.references :user, null: false, foreign_key: true
      t.string :code, null: false
      t.references :granted_by, null: false, foreign_key: { to_table: :users }
      t.references :revoked_by, foreign_key: { to_table: :users }
      t.datetime :revoked_at
      t.timestamps

      t.index %i[user_id code], unique: true, where: "revoked_at IS NULL", name: "index_active_user_certifications"
      t.check_constraint "(revoked_at IS NULL) = (revoked_by_id IS NULL)", name: "certification_revocation_complete"
    end
  end
end
