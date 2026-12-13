# Check-lists, emergency procedures and test program, copied from the mobile app by
# script/sync_flight_procedures. Never edit the wording here or in the JSON.
module FlightProcedures
  DIRECTORY = Rails.root.join("config/flight_procedures")
  CONTENT = JSON.parse(DIRECTORY.join("flight-tests.json").read).freeze
  PREPARATION = JSON.parse(DIRECTORY.join("preparation.json").read).freeze

  DOCUMENTS = {
    "Check-list" => { version: CONTENT.fetch("checklistVersion"), edited_on: CONTENT.fetch("checklistEditedAt") },
    "Emergency procedures" => { version: CONTENT.fetch("emergencyVersion"), edited_on: CONTENT.fetch("emergencyEditedAt") }
  }.freeze

  PHASES = CONTENT.fetch("phases").index_by { |phase| phase.fetch("number") }.freeze
  BLOCKS = PHASES.values.flat_map { |phase| phase.fetch("blocks") }.index_by { |block| block.fetch("id") }.freeze
  EMERGENCIES = CONTENT.fetch("emergencies").index_by { |emergency| emergency.fetch("code") }.freeze
  PROGRAM = CONTENT.fetch("program").index_by { |item| item.fetch("order") }.freeze

  # Items of the lists signed before a flight, by list.
  LISTS = {
    "phase_00" => PREPARATION.fetch("phase00"),
    "phase_0" => PREPARATION.fetch("phase0"),
    "equipment" => CONTENT.fetch("equipment").map { |item| { "id" => item["id"], "title" => item["title"], "detail" => item["check"] } }
  }.transform_values(&:freeze).freeze

  module_function

  def program_label(order)
    item = PROGRAM[order]
    item ? [ item["number"], item["title"] ].compact.join(" · ") : "Item #{order}"
  end

  def block_title(id)
    BLOCKS.dig(id, "title") || id
  end
end
