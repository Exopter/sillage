require "test_helper"

class IdentifierSequenceTest < ActiveSupport::TestCase
  test "validated unsaved flights reserve distinct identifiers" do
    first = Flight.new(user: users(:julien), name: "First", started_at: Time.utc(2099))
    second = Flight.new(user: users(:julien), name: "Second", started_at: Time.utc(2099))
    assert first.valid?
    assert second.valid?
    assert_equal "P#{first.pilot_id}-S01", first.code
    assert_equal "P#{second.pilot_id}-S02", second.code
    assert_not_equal first.code, second.code
    first.save!
    second.save!
  end

  test "pilot and environment each start their own sequence" do
    first = Flight.create!(user: users(:julien))
    other = Flight.create!(user: users(:member))
    tunnel = Flight.create!(user: users(:julien), environment: "tunnel")
    assert_equal "P#{first.pilot_id}-S01", first.code
    assert_equal "P#{other.pilot_id}-S01", other.code
    assert_equal "P#{first.pilot_id}-T01", tunnel.code
  end

  test "technical references remain stable across date and name changes" do
    flight = Flight.create!(user: users(:julien), name: "First")
    original = flight.code
    flight.update!(name: "Changed", flown_on: Date.yesterday)
    assert_equal original, flight.reload.code
  end
end

class ConcurrentIdentifierTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  test "concurrent record creation commits unique flight codes" do
    flight_ids = []
    user_id = users(:julien).id
    gate = Queue.new
    threads = 4.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          gate.pop
          flight = Flight.create!(user_id:, name: "Concurrent identifiers", started_at: Time.utc(2098))
          [ flight.id, flight.code ]
        end
      end
    end
    4.times { gate << true }
    results = threads.map(&:value)
    flight_ids = results.map(&:first)
    assert_equal 4, results.map { |result| result[1] }.uniq.size
    assert_equal 4, Flight.where(id: flight_ids).count
  ensure
    threads&.each(&:join)
    Flight.where(name: "Concurrent identifiers").delete_all
  end
end
