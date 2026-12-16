# One operational lifecycle for the campaign and logbook. Recording jobs run independently.
class FlightProgress
  STATES = %w[planned preparation ready in_flight landed debriefed cancelled].freeze

  def self.for_test_flight(record)
    state = record.state
    return "cancelled" if state.jump_cancelled || (state.stopped_reason && !state.phase_starts.key?(2) && !state.flew?)
    return "debriefed" if record.debriefed? || (state.ended? && record.flight&.saved_debrief)
    return "landed" if state.phase >= TestFlight::LAST_PHASE
    if state.phase == 2
      ascent = FlightProcedures::PHASES.fetch(2)["blocks"].pluck("id")
      return "in_flight" if ascent.intersect?(state.first_signatures.keys + state.blocks.keys)

      operation = record.flight_operation
      return !operation.closed? && operation.prerequisites.empty? ? "ready" : "preparation"
    end
    return "in_flight" if state.phase > 2
    return "preparation" if state.first_signatures.any? || state.blocks.any?

    "planned"
  end

  def initialize(flight)
    @flight = flight
  end

  def status
    return "cancelled" if @flight.cancelled?
    return self.class.for_test_flight(@flight.test_flight) if @flight.test_flight
    return standalone_status if !@flight.flight_operation_id || @flight.tunnel?

    # A recording can start and stop on the ground. Only flight checks establish these milestones.
    return after_landing if signed?("flight_7")
    return "in_flight" if signed?("flight_2")
    unless signed?("flight_1") || signed?("flight_3")
      # Historical log entries without an operational checklist.
      return after_landing if @flight.logged? || @flight.landing_at || @flight.completed? || @flight.analysed?

      return "planned"
    end

    required = campaign.checklist_for(@flight).phase("flight_1")["items"].pluck("id")
    return "preparation" if required.empty? || (required - signed_keys("flight_1")).any?
    return "preparation" if campaign.closed? || campaign.gates.any?

    "ready"
  end

  private

  def campaign
    @flight.flight_operation
  end

  def signed_keys(list)
    campaign.checks_for(list, flight: @flight).keys
  end

  def signed?(list)
    signed_keys(list).any?
  end

  def after_landing
    @flight.saved_debrief ? "debriefed" : "landed"
  end

  def standalone_status
    return "in_flight" if @flight.live?
    return @flight.remote_start_requested_at ? "preparation" : "planned" if @flight.preparation?

    after_landing
  end
end
