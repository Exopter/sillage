# People who follow a campaign without a role in it. They never sign.
class CreateFlightOperationFollowers < ActiveRecord::Migration[8.1]
  def change
    create_table :flight_operation_followers do |t|
      t.references :flight_operation, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
    end
    add_index :flight_operation_followers, [ :flight_operation_id, :user_id ], unique: true, name: "index_operation_followers_on_operation_and_user"
  end
end
