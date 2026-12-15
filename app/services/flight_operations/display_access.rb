require "openssl"

module FlightOperations
  # The personal pass that opens the onboard Display to the phone of a crew member.
  # The Display derives the key of a pass from its own recorder key, so it checks one
  # without a network. The recorder key itself stays here: it also allows maintenance.
  # Format and rules: "Campaign pass" in the V2 firmware README.
  class DisplayAccess
    DOMAIN = "exopter/fdr/display-pass/v1\0".b
    VERSION = 1
    VIEW, COMMAND, CHECKLIST, PILOT = 1, 2, 4, 8

    def self.key(recorder_key, pass)
      OpenSSL::HMAC.digest("SHA256", recorder_key, DOMAIN + pass)
    end

    def self.encode(rights:, generation:, user_id:, campaign_id:)
      [ VERSION, rights, 0, generation, user_id, campaign_id ].pack("CCS<L<L<L<")
    end

    # What each person of a campaign may do, by account.
    def self.rights(operation)
      operation.crew_members.select(&:active_holder?).each_with_object(Hash.new(0)) do |member, rights|
        rights[member.user_id] |= VIEW | COMMAND
        # One phone sends the climb checklist: the operator holds it in the helicopter.
        rights[member.user_id] |= CHECKLIST if member.role == "flightOperator"
        rights[member.user_id] |= PILOT if member.role == "pilot"
      end
    end

    def self.expires_at(operation)
      (operation.ends_on + 2).in_time_zone(operation.zone)
    end

    def self.open?(operation, now)
      !operation.closed? && now < expires_at(operation)
    end

    def initialize(operation, user, now: Time.current)
      @operation, @user, @now = operation, user, now
    end

    # Changes whenever the phone must fetch its pass again. Reveals nothing about the key.
    def id
      pass && pass[:id]
    end

    # Nil when the person has no role, or the aircraft no linked Display.
    def pass
      return @pass if defined?(@pass)

      @pass = issue
    end

    private

    def issue
      return unless self.class.open?(@operation, @now)

      rights = self.class.rights(@operation)[@user.id]
      return if rights.zero?

      display = @operation.aircraft&.installed_display
      recorder_key = display&.fdr_auth_key if display&.initialized?
      return unless recorder_key

      pass = self.class.encode(rights:, generation: generation(display), user_id: @user.id, campaign_id: @operation.id)
      key = self.class.key(recorder_key, pass)
      expires = self.class.expires_at(@operation).utc.iso8601
      { id: Digest::SHA256.hexdigest(key + expires).first(16), device_id: display.device_id,
        pass: Base64.strict_encode64(pass), key: Base64.strict_encode64(key), expires: }
    rescue EmbeddedController::AuthenticationKeyError => error
      Rails.logger.error("Display pass unavailable for campaign #{@operation.id}: #{error.message}")
      nil
    end

    # Raised when somebody who could open this Display no longer can, or may do less.
    # Comparing the holders covers every cause: crew, certification, account, dates, aircraft.
    def generation(display)
      current = holders
      return display.display_pass_generation if display.display_pass_holders == current

      display.with_lock do
        current_rights = current.to_h { |holder| holder.rpartition(":").values_at(0, 2) }
        lost = display.display_pass_holders.any? do |holder|
          account, _, previous = holder.rpartition(":")
          (previous.to_i & ~current_rights[account].to_i).positive?
        end
        display.update!(display_pass_holders: current,
          display_pass_generation: display.display_pass_generation + (lost ? 1 : 0))
        display.display_pass_generation
      end
    end

    def holders
      @operation.aircraft.flight_operations.open.includes(crew_members: { user: :active_certifications })
        .select { |operation| self.class.open?(operation, @now) }
        .flat_map { |operation| self.class.rights(operation).map { |user_id, rights| [ operation.id, user_id, rights ].join(":") } }.sort
    end
  end
end
