# What one flight showed for one item of the test program.
class TestFlightResult < ApplicationRecord
  RESULTS = { "ok" => "OK", "notOK" => "Not OK", "notTried" => "Not tried" }.freeze

  belongs_to :test_flight, inverse_of: :results

  validates :item, inclusion: { in: FlightProcedures::PROGRAM.keys }
  validates :result, inclusion: { in: RESULTS.keys }
end
