module Imu
  # Wing zeros measured by the onboard Display and forwarded by the phone that ordered them.
  # The Display applies the rules of Imu::Zero to the live attitude; here only the result arrives.
  class DisplayZeros
    class Forbidden < StandardError; end
    class Invalid < StandardError; end

    MODULES = { "central" => "CENTRAL", "seat" => "SEAT" }.freeze
    PROFILES = { "belly" => Mount::BELLY, "upsideDown" => Mount::UPSIDE_DOWN }.freeze
    MAX_AGE = 30.days

    def initialize(display, user, measured_at:, now: Time.current)
      @display, @user, @now = display, user, now
      # The clock of a phone may be slightly ahead.
      @measured_at = [ measured_at, now ].min
    end

    # `modules` maps central and seat to their mounting and zero; a nil zero removes it.
    # Returns what became of each one.
    def call(modules)
      raise Forbidden unless allowed?
      raise Invalid, "This measurement is too old." if @measured_at < @now - MAX_AGE

      values = modules.slice(*MODULES.keys)
      raise Invalid, "Send the zero of at least one module." if values.empty?
      values.each_value { |value| validate!(value) }
      Assembly.transaction { values.to_h { |name, value| [ name, record(name, value) ] } }
    end

    private

    def allowed?
      return true if @user.recorder_ownerships.active.exists?(embedded_controller: @display)

      FlightOperation.open.where(id: FlightOperationCrewMember.where(user: @user).select(:flight_operation_id)).any? do |operation|
        FlightOperations::DisplayAccess.open?(operation, @now) &&
          FlightOperations::DisplayAccess.rights(operation)[@user.id].anybits?(FlightOperations::DisplayAccess::COMMAND) &&
          operation.aircraft&.installed_display == @display
      end
    end

    def validate!(value)
      raise Invalid, "Unknown IMU mounting." unless value["mounting"].in?([ *PROFILES.keys, "installed" ])
      zero = value["zero"]
      return if zero.nil?
      raise Invalid, "Invalid zero." unless Mount.zero?(zero) && Mount.angle_deg(zero) <= Zero::TILT_LIMIT_DEG
    end

    def record(name, value)
      assembly = modules_of_display[MODULES.fetch(name)]
      return "not_installed" unless assembly

      # "installed" is the mounting provisioned on the board: only the assembly knows which one.
      profile = PROFILES[value["mounting"]] || assembly.imu_mount_profile_at(@measured_at)
      return "mounting_unknown" unless Mount.installed?(profile)

      assembly.record_measured_imu_zero!(value["zero"], profile:, at: @measured_at, user: @user, device_id: @display.device_id)
      "recorded"
    end

    def modules_of_display
      @modules_of_display ||= begin
        parent = @display.assembly&.parent_id
        parent ? Assembly.where(parent_id: parent, fdr_component_type: MODULES.values).order(:id).index_by(&:fdr_component_type) : {}
      end
    end
  end
end
