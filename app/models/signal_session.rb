class SignalSession < ApplicationRecord
  after_commit(on: %i[create update]) { FlightActivitiesJob.refresh(flight_id) if saved_change_to_flight_id? || saved_change_to_status? }

  STATUSES = %w[live syncing completed discarded failed].freeze

  belongs_to :flight, optional: true
  belongs_to :user
  has_many :signal_batches, dependent: :delete_all
  has_many :operator_events, dependent: :delete_all
  has_one_attached :raw_capture

  before_validation :assign_defaults, on: :create

  validates :uuid, :started_at, presence: true
  validates :uuid, uniqueness: true
  validates :status, inclusion: { in: STATUSES }
  validates :materialization_status, inclusion: { in: %w[pending complete failed] }
  validates :mavlink_system_id, :mavlink_component_id,
    inclusion: { in: 1..255 }, allow_nil: true

  scope :recent, -> { order(started_at: :desc) }
  scope :accessible_to, ->(user) {
    user&.signal_access? ? where(flight_id: Flight.visible_to(user).select(:id)).or(where(user:, flight_id: nil)) : none
  }

  def acknowledge!(sequence)
    return if sequence.to_i <= last_acknowledged_sequence

    update!(last_acknowledged_sequence: sequence)
  end

  def complete!(ended_at: Time.current)
    with_lock do
      return if status.in?(%w[completed discarded])

      update!(status: "completed", ended_at:)
      return unless flight

      flight.with_lock do
        active_sessions = flight.signal_sessions.where(status: %w[live syncing]).exists?
        if flight.live? && !active_sessions
          flight.update!(status: "waiting_for_recording", ended_at: flight.ended_at || ended_at)
        end
      end
    end
  end

  def observe_mavlink_identity!(system_id:, component_id: nil)
    metadata = station_metadata.deep_dup
    observed_system_ids = Array(metadata["observed_mavlink_system_ids"])
    observed_component_ids = Array(metadata["observed_mavlink_component_ids"])
    metadata["observed_mavlink_system_ids"] = (observed_system_ids + [ system_id ]).compact.uniq
    metadata["observed_mavlink_component_ids"] = (observed_component_ids + [ component_id ]).compact.uniq

    attributes = { station_metadata: metadata }
    attributes[:mavlink_system_id] = system_id if mavlink_system_id.nil?
    attributes[:mavlink_component_id] = component_id if mavlink_component_id.nil? && component_id
    attributes.delete(:station_metadata) if metadata == station_metadata
    update!(attributes) if attributes.any?
  end

  private

  def assign_defaults
    self.uuid ||= SecureRandom.uuid
    self.started_at ||= Time.current
  end
end
