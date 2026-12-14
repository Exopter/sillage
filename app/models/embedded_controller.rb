require "base64"

class EmbeddedController < ApplicationRecord
  DEVICE_ID_PATTERN = FdrIdentity::DeviceId::PATTERN
  FDR_AUTH_KEY_BYTES = 32
  FDR_AUTH_ENCRYPTION_PURPOSE = "sillage fdr authentication key v1"

  class AuthenticationKeyError < StandardError; end

  belongs_to :part, optional: true, inverse_of: :embedded_controller
  has_many :fdr_board_installations, dependent: :restrict_with_error
  has_one :active_fdr_board_installation, -> { active }, class_name: "FdrBoardInstallation"
  has_many :imu_checks, dependent: :restrict_with_error
  has_one :signal_presence, dependent: :destroy
  has_many :recorder_connections, dependent: :destroy
  has_many :fdr_wifi_profiles, -> { ordered }, dependent: :destroy
  has_many :fdr_wifi_uploads, dependent: :restrict_with_error
  has_many :fdr_import_commands, dependent: :restrict_with_error
  has_many :fdr_recording_commands, dependent: :restrict_with_error
  has_many :wifi_credentials, through: :fdr_wifi_profiles
  has_many :device_activities, -> { recent }, dependent: :restrict_with_error
  has_many :recorder_ownerships, dependent: :restrict_with_error
  has_one :active_recorder_ownership, -> { active }, class_name: "RecorderOwnership"
  has_many :recorder_claims, dependent: :destroy
  has_many :lite_recording_uploads, dependent: :restrict_with_error

  normalizes :device_id, with: ->(identifier) { FdrIdentity::DeviceId.normalize(identifier) }
  normalizes :device_model, :last_seen_firmware, with: ->(value) { value.to_s.strip.presence }

  validates :part_id, uniqueness: true, allow_nil: true
  validates :device_id, uniqueness: true, allow_nil: true, length: { maximum: 64 }
  validates :device_id, format: { with: DEVICE_ID_PATTERN }, allow_nil: true
  validates :device_model, :last_seen_firmware, length: { maximum: 128 }, allow_nil: true
  validates :mavlink_system_id, :mavlink_component_id,
    inclusion: { in: 1..255 }, allow_nil: true
  validate :mavlink_component_requires_system
  validate :part_has_controller_function
  after_create :bind_legacy_installed_board

  scope :ordered, -> { order(Arel.sql("device_id IS NULL, device_id")) }

  def connection_snapshot(at: Time.current)
    transports = recorder_connections.select { |connection| connection.fresh?(at:) }.map(&:transport)
    transports << "wifi" if signal_presence&.fresh?(at:)
    if firmware_update["observed_at"].to_i > (at - SignalPresence::FRESHNESS).to_i
      transports << (firmware_update["transport"] == "usb" ? "usb-c" : "wifi")
    end
    {
      device_id:, firmware: last_seen_firmware,
      firmware_status: firmware_update.present? ? FirmwareCheckIn.status_label(firmware_update) : nil,
      transports: transports.uniq.sort,
      last_seen_at: [ last_identified_at, signal_presence&.last_seen_at ].compact.max
    }
  end

  def display_name
    assembly ? assembly.selection_label : "FDR setup required"
  end

  def recorder_identity(at: nil)
    recorded_assembly = at ? assembly_at(at) : assembly
    {
      device_id: device_id,
      model: device_model,
      firmware: last_seen_firmware,
      assembly: recorded_assembly && {
        name: recorded_assembly.display_name,
        identity_label: recorded_assembly.identity_label,
        serial_number: recorded_assembly.serial_number,
        functional_configuration: recorded_assembly.functional_configuration,
        assembly_method: recorded_assembly.assembly_method
      }.tap do |identity|
        if recorded_assembly.fdr_component_type.present?
          identity[:component_type] = recorded_assembly.fdr_component_type
          identity[:system] = recorded_assembly.fdr_system_at(at)&.fdr_identity_context
        end
      end
    }
  end

  def technical_reference
    FdrIdentity::DeviceId.label(device_id).presence || part&.internal_number.presence || "Not identified"
  end

  def assembly
    active_fdr_board_installation&.assembly || (part&.assembly unless fdr_board_installations.exists?)
  end

  def imu_mount_profile(at: nil)
    (at ? assembly_at(at) : assembly)&.imu_mount_profile_at(at) || Imu::Mount::NATIVE
  end

  def imu_zero(at: nil)
    (at ? assembly_at(at) : assembly)&.imu_zero_at(at)
  end

  def assembly_at(time)
    fdr_board_installations.covering(time).recent.first&.assembly ||
      (part&.assembly_at(time) unless fdr_board_installations.exists?)
  end

  def forge_identifier
    assembly&.serial_number.presence || id
  end

  def active_installation
    installation_at(Time.current)
  end

  def installation_at(time)
    recorded_assembly = assembly_at(time)
    owner = recorded_assembly&.fdr_system_at(time) || recorded_assembly
    owner&.installations&.covering(time)&.includes(:aircraft)&.recent&.first
  end

  def aircraft
    active_installation&.aircraft
  end

  def mavlink_identity
    return {} unless mavlink_system_id

    { "system_id" => mavlink_system_id, "component_id" => mavlink_component_id }.compact
  end

  def mavlink_identity_label
    return unless mavlink_system_id

    [ "System #{mavlink_system_id}", ("component #{mavlink_component_id}" if mavlink_component_id) ].compact.join(" · ")
  end

  def snapshot
    {
      "device_id" => device_id,
      "model" => device_model,
      "firmware" => last_seen_firmware,
      "mavlink" => mavlink_identity
    }
  end

  def initialized?
    fdr_auth_key_installed_at.present?
  end

  def flight_command_key
    return unless initialized?

    key = fdr_auth_key
    key if key&.bytesize == FDR_AUTH_KEY_BYTES
  rescue AuthenticationKeyError
    nil
  end

  def ensure_fdr_auth_key!
    with_lock do
      existing = fdr_auth_key
      return existing if existing.present?

      key = SecureRandom.random_bytes(FDR_AUTH_KEY_BYTES)
      encrypted = self.class.fdr_auth_encryptor.encrypt_and_sign(
        Base64.strict_encode64(key),
        purpose: FDR_AUTH_ENCRYPTION_PURPOSE
      )
      update!(fdr_auth_key_ciphertext: encrypted)
      key
    end
  end

  # Linked to an account from the mobile app.
  def app_owned?
    recorder_ownerships.active.exists?
  end

  # Stores a key generated elsewhere (a mobile app claim) as installed.
  def install_fdr_auth_key!(key, at: Time.current)
    raise ArgumentError, "The key must be #{FDR_AUTH_KEY_BYTES} bytes." unless key.bytesize == FDR_AUTH_KEY_BYTES

    encrypted = self.class.fdr_auth_encryptor.encrypt_and_sign(
      Base64.strict_encode64(key),
      purpose: FDR_AUTH_ENCRYPTION_PURPOSE
    )
    update!(fdr_auth_key_ciphertext: encrypted, fdr_auth_key_installed_at: at)
  end

  def revoke_fdr_auth_key!
    update!(fdr_auth_key_ciphertext: nil, fdr_auth_key_installed_at: nil)
  end

  def fdr_auth_key
    return if fdr_auth_key_ciphertext.blank?

    encoded_key = self.class.fdr_auth_encryptor.decrypt_and_verify(
      fdr_auth_key_ciphertext,
      purpose: FDR_AUTH_ENCRYPTION_PURPOSE
    )
    Base64.strict_decode64(encoded_key)
  rescue ActiveSupport::MessageEncryptor::InvalidMessage,
         ActiveSupport::MessageVerifier::InvalidSignature,
         ArgumentError => error
    raise AuthenticationKeyError, "The recorder authentication key cannot be decrypted.", cause: error
  end

  def fdr_auth_key_encoded
    [ ensure_fdr_auth_key! ].pack("m0").tr("+/", "-_").delete("=")
  end

  def record_activity!(event_type, source:, actor: nil, details: {}, occurred_at: Time.current)
    details = details.merge(recorder_identity: recorder_identity(at: occurred_at).slice(:device_id, :assembly))
    device_activities.create!(event_type:, source:, actor:, details:, occurred_at:)
  end

  def self.fdr_auth_encryptor
    secret = Rails.application.key_generator.generate_key(
      "sillage fdr authentication keys",
      32
    )
    ActiveSupport::MessageEncryptor.new(secret, cipher: "aes-256-gcm")
  end

  private

  def bind_legacy_installed_board
    installation = part&.active_part_installation
    return unless installation&.assembly&.controlled_fdr?

    installation.assembly.fdr_board_installations.create!(embedded_controller: self, installed_at: installation.installed_at)
  end

  def part_has_controller_function
    return if part.nil? || part.function&.code == "CONTROLLER"

    errors.add(:part, "must have the Controller function")
  end

  def mavlink_component_requires_system
    return if mavlink_component_id.nil? || mavlink_system_id.present?

    errors.add(:mavlink_system_id, "must be set when a MAVLink component ID is present")
  end
end
