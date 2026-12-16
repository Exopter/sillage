class CreateFlightActivities < ActiveRecord::Migration[8.1]
  def change
    add_column :app_tokens, :activity_token, :string
    add_index :app_tokens, :activity_token, unique: true
    add_column :app_tokens, :activity_sandbox, :boolean, null: false, default: false

    create_table :flight_activities do |t|
      t.references :app_token, null: false, foreign_key: { on_delete: :cascade }
      t.references :flight, null: false, foreign_key: { on_delete: :cascade }
      t.string :update_token
      t.string :state_digest
      t.datetime :started_at
      t.timestamps
      t.index %i[flight_id app_token_id], unique: true
    end
  end
end
