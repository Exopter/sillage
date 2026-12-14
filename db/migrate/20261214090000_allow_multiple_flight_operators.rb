class AllowMultipleFlightOperators < ActiveRecord::Migration[8.1]
  def change
    table = :flight_operation_crew_members
    remove_index table, [ :flight_operation_id, :role ], name: "index_operation_crew_on_role", unique: true
    add_index table, [ :flight_operation_id, :role ], name: "index_operation_crew_on_single_role",
      unique: true, where: "role <> 'flightOperator'"
    add_index table, [ :flight_operation_id, :user_id ], name: "index_operation_crew_on_operator",
      unique: true, where: "role = 'flightOperator'"
  end
end
