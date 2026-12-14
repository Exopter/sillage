# The check-list record of one flight of an operation. The flight itself, with its recording,
# is an ordinary Flight.
class TestFlight < ApplicationRecord
  LAST_PHASE = 7
  # Reached once only the debrief is left.
  ENDED = 8

  State = Struct.new(:phase, :first_signatures, :blocks, :phase_starts, :jump_cancelled, :stopped_reason, :ended_at, keyword_init: true) do
    def ended?
      phase == ENDED
    end

    def flew?
      phase_starts.key?(4)
    end
  end

  belongs_to :flight_operation, inverse_of: :test_flights
  belongs_to :flight, optional: true
  belongs_to :recorded_by, class_name: "User", optional: true
  has_many :actions, -> { order(:occurred_at, :id) }, class_name: "TestFlightAction", dependent: :destroy, inverse_of: :test_flight
  has_many :results, class_name: "TestFlightResult", dependent: :destroy, inverse_of: :test_flight

  validates :uid, :started_at, :checklist_version, presence: true
  validates :number, numericality: { only_integer: true, greater_than: 0 }
  validates :seat_setting, :drop_altitude, :debriefed_by, length: { maximum: 200 }
  validates :exit_quality, :feeling, :findings, length: { maximum: 4_000 }

  def title
    "F#{number}"
  end

  def debriefed?
    debriefed_at.present?
  end

  # What the debrief still needs before it can be finished. Twin of missingInDebrief in the mobile app.
  def missing_in_debrief
    return "The pilot feeling is needed" if feeling.blank?
    return unless state.flew?
    return "The exit quality is needed" if exit_quality.blank?

    open = items.size - (items & results.map(&:item)).size
    "#{open} test #{"item".pluralize(open)} #{open == 1 ? "needs" : "need"} a result" if open.positive?
  end

  # The block to sign next, while the check-list is ticked.
  def current_block(current = state)
    phase = FlightProcedures::PHASES[current.phase]
    phase["blocks"].find { |block| !current.blocks.key?(block["id"]) } if phase && phase["kind"] == "ticked"
  end

  # Where the flight stands, replayed from its actions. Twin of flightState in the mobile app.
  def state
    state = State.new(phase: 1, first_signatures: {}, blocks: {}, phase_starts: { 1 => started_at }, jump_cancelled: false)
    actions.each do |action|
      next if action.undone_at

      case action.kind
      when "checked" then state.first_signatures[action.block] ||= action
      when "validated", "skipped" then close_block(state, action)
      when "reached" then enter(state, action.phase, action.occurred_at) if action.phase > state.phase
      when "jumpCancelled"
        unless state.jump_cancelled || state.phase >= LAST_PHASE
          state.jump_cancelled = true
          enter(state, LAST_PHASE, action.occurred_at)
        end
      when "stopped"
        unless state.phase == ENDED
          state.stopped_reason = action.reason
          enter(state, ENDED, action.occurred_at)
        end
      end
    end
    state
  end

  # Keeps the Flight in step: prepared while it runs, then waiting for its recording. A flight
  # that already received data is never touched.
  def sync_flight!(user)
    self.flight ||= build_operation_flight(user)
    if flight.persisted? && flight.signal_sessions.exists?
      current = state
      if current.ended? || current.phase >= LAST_PHASE
        SignalSession.finish_telemetry!(flight, current.ended_at || current.phase_starts[LAST_PHASE] || Time.current)
      end
      return
    end
    return if flight.flight_import_id || !flight.status.in?(%w[preparation waiting_for_recording completed])

    current = state
    status = if !current.ended? then "preparation"
    elsif current.stopped_reason then "completed"
    else "waiting_for_recording"
    end
    flight.assign_attributes(status:, started_at:, ended_at: current.ended_at)
    flight.save! if flight.changed?
    save! if changed?
  end

  private

  def build_operation_flight(user)
    owner = user || flight_operation.created_by
    Flight.new(flight_operation:, user: owner, pilot: flight_operation.pilot || owner, aircraft: flight_operation.aircraft, visibility: "team",
      environment: "sky", location: flight_operation.location, flown_on: flight_operation.today(started_at),
      description: "#{title} · #{flight_operation.name}")
  end

  def close_block(state, action)
    return if state.blocks.key?(action.block)

    state.blocks[action.block] = action
    # Phase 3 waits for the pilot to leave the skid; the others run on.
    return if state.phase == 3 || state.ended?

    open = FlightProcedures::PHASES.fetch(state.phase).fetch("blocks").pluck("id") - state.blocks.keys
    enter(state, state.phase + 1, action.occurred_at) if open.empty?
  end

  def enter(state, phase, time)
    state.phase = phase
    state.phase_starts[phase] = time
    state.ended_at = time if phase == ENDED
  end
end
