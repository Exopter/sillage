class AllowMultipleCampaignPilots < ActiveRecord::Migration[8.1]
  def change
    table = :flight_operation_crew_members
    add_index table, [ :flight_operation_id, :user_id ], name: "index_operation_crew_on_pilot",
      unique: true, where: "role = 'pilot'"
    add_index table, [ :flight_operation_id, :role ], name: "index_operation_crew_on_unique_roles",
      unique: true, where: "role NOT IN ('flightOperator', 'pilot')"
    remove_index table, [ :flight_operation_id, :role ], name: "index_operation_crew_on_single_role",
      unique: true, where: "role <> 'flightOperator'"
  end
end
