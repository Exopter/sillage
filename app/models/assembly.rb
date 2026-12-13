class Assembly < ApplicationRecord
  include AssetIdentifiable

  EXOFDR_SERIAL_PATTERN = /\AEXOFDR-(?:LITE-V1|V(?:\d+-(?:PERF|PCB)|(?:[2-9]|[1-9]\d+)-(?:SYSTEMS|SEAT|CENTRAL|AIRSPEED|DISPLAY|PACK|LITE)))-\d{2,}\z/
  ASSEMBLY_TYPES = [ "ExoFDR", "Parachute", "Exowing" ].freeze
  ASSEMBLY_METHODS = { "PERF" => "Perfboard", "PCB" => "PCB" }.freeze
  FDR_COMPONENT_TYPES = { "SYSTEMS" => "Systems", "SEAT" => "Seat", "CENTRAL" => "Central", "AIRSPEED" => "AirSpeed", "DISPLAY" => "Display", "PACK" => "Battery Pack", "LITE" => "ExoFDR Lite V1" }.freeze
  FDR_MODULE_TYPES = %w[SEAT CENTRAL AIRSPEED DISPLAY PACK].freeze
  # A system holds one module of each type, and as many of these as it needs.
  FDR_REPEATABLE_MODULE_TYPES = %w[PACK].freeze
  include FdrAssemblyHierarchy
  SERVICEABILITY_STATES = %w[in_preparation serviceable in_maintenance quarantined retired].freeze

  belongs_to :parent, class_name: "Assembly", optional: true, inverse_of: :children
  belongs_to :fdr_functional_configuration, optional: true
  has_many :children, class_name: "Assembly", foreign_key: :parent_id,
    inverse_of: :parent, dependent: :restrict_with_error
  has_many :part_installations, dependent: :restrict_with_error
  has_many :active_part_installations, -> { active }, class_name: "PartInstallation"
  has_many :parts, through: :active_part_installations
  has_many :installations, as: :installable, dependent: :restrict_with_error
  has_many :fdr_board_installations, dependent: :restrict_with_error
  has_one :active_fdr_board_installation, -> { active }, class_name: "FdrBoardInstallation"
  has_many :flights, foreign_key: :fdr_id, inverse_of: :fdr, dependent: :restrict_with_error
  has_many :wing_returns, dependent: :restrict_with_error
  has_many :wing_releases, dependent: :restrict_with_error

  normalizes :internal_number, with: ->(number) { number.to_s.strip.upcase.presence }
  normalizes :serial_number, with: ->(number) { number.to_s.strip.upcase.presence }

  before_create :assign_exofdr_serial_number
  before_save :record_imu_mount_change
  after_save :synchronize_mounted_part_retirement, if: :saved_change_to_serviceability_state?
  before_destroy :prevent_deletion_with_references, prepend: true

  validates :name, presence: true, unless: :controlled_fdr?
  # Nil identifies pre-existing generic equipment, never offered for new Hangar assemblies.
  validates :assembly_type, inclusion: { in: ASSEMBLY_TYPES }, allow_nil: true
  validates :fdr_functional_configuration, presence: true, if: :controlled_fdr?
  validates :assembly_method, inclusion: { in: ASSEMBLY_METHODS.keys }, if: -> { controlled_fdr? && !fdr_system? }
  validates :internal_number, uniqueness: true, allow_nil: true
  validates :internal_number, format: { with: AssetIdentifier::PATTERN }, allow_nil: true
  validates :serial_number, uniqueness: { case_sensitive: false }, allow_blank: true
  validates :serial_number, format: { with: EXOFDR_SERIAL_PATTERN }, allow_blank: true, if: :controlled_fdr?
  validates :serial_number, presence: true, if: :controlled_fdr?, on: :update
  validates :serial_number, length: { maximum: 29 }, allow_blank: true, if: :controlled_fdr?
  validates :serviceability_state, inclusion: { in: SERVICEABILITY_STATES }
  validates :imu_mount_profile, inclusion: { in: Imu::Mount::LABELS.keys }
  validate :exofdr_serial_number_is_generated, on: :create
  validate :serial_number_is_immutable, on: :update
  validate :configuration_is_immutable, on: :update
  validate :retirement_requires_detachment
  validate :parent_does_not_create_cycle
  validate :parent_does_not_conflict_with_aircraft_installation
  validate :serviceable_assembly_has_controlled_identity

  scope :roots, -> { where(parent_id: nil) }
  scope :not_retired, -> { where.not(serviceability_state: "retired") }
  scope :ordered, -> { order(:internal_number) }

  def snapshot(at: nil, tree: nil)
    unless at || tree
      nodes = [ self, *Assembly.where(id: descendant_ids) ]
      ActiveRecord::Associations::Preloader.new(records: nodes,
        associations: [ :fdr_functional_configuration, { parts: [ :function, :embedded_controller ] } ]).call
      tree = nodes.drop(1).group_by(&:parent_id)
    end
    recorded_parts = if at
      Part.where(id: part_installations.covering(at).select(:part_id)).includes(:function, :embedded_controller).ordered
    else
      parts.sort_by { |part| [ part.internal_number.nil? ? 1 : 0, part.internal_number.to_s ] }
    end
    {
      "internal_number" => internal_number,
      "name" => name,
      "serial_number" => serial_number,
      "serviceability_state" => serviceability_state,
      "assembly_type" => assembly_type,
      "functional_configuration" => fdr_functional_configuration&.snapshot,
      "assembly_method" => assembly_method,
      "imu_mount_profile" => imu_mount_profile_at(at),
      "imu_mount_changed_at" => imu_mount_change_at(at)&.fetch("effective_at"),
      "parts" => recorded_parts.map(&:snapshot),
      "assemblies" => at ? [] : Array(tree[id]).sort_by { |child| [ child.internal_number.nil? ? 1 : 0, child.internal_number.to_s ] }.map { |child| child.snapshot(tree:) },
      # Parent assignments and mutable asset metadata have no temporal history.
      "history_limitations" => at ? [ "Subassembly membership is not recorded historically.", "Asset metadata reflects the time of capture." ] : []
    }.tap do |configuration|
      if fdr_component_type.present?
        configuration["component_type"] = fdr_component_type
        configuration["history_limitations"] = at ? [ "Asset metadata reflects the time of capture." ] : []
        configuration["assemblies"] = fdr_modules_at(at).map { |mod| mod.snapshot(at:) } if fdr_system? && at
        board = at ? fdr_board_installations.covering(at).includes(:embedded_controller).recent.first&.embedded_controller : embedded_controller
        configuration["board_device_id"] = board&.device_id unless fdr_system?
      end
      # Preserve reference digests for existing assemblies with no installation profile.
      if configuration["imu_mount_changed_at"].nil? && configuration["imu_mount_profile"] == Imu::Mount::NATIVE
        configuration.except!("imu_mount_profile", "imu_mount_changed_at")
      end
    end
  end

  def descendant_ids
    return [] unless persisted?

    sql = self.class.sanitize_sql_array([ <<~SQL, id ])
      WITH RECURSIVE descendants AS (
        SELECT id FROM assemblies WHERE parent_id = ?
        UNION
        SELECT assemblies.id FROM assemblies JOIN descendants ON assemblies.parent_id = descendants.id
      ) SELECT id FROM descendants
    SQL
    self.class.connection_pool.with_connection { |connection| connection.select_values(sql) }
  end

  def contains_part?(part)
    snapshot_part_numbers.include?(part.internal_number)
  end

  def controller_part
    parts.includes(:function, :embedded_controller).find { |part| part.function.code == "CONTROLLER" }
  end

  def embedded_controller
    active_fdr_board_installation&.embedded_controller || (controller_part&.embedded_controller unless fdr_board_installations.exists?)
  end

  def serial_label
    serial_number.presence || "Not assigned"
  end

  def identity_label
    controlled_fdr? ? serial_label : "Asset ID #{internal_number}"
  end

  def display_name
    controlled_fdr? ? serial_label : name
  end

  def imu_mount_profile_at(time = nil)
    return imu_mount_profile unless time
    imu_mount_change_at(time)&.fetch("profile") || Imu::Mount::NATIVE
  end

  # Active wing zero: the installed IMU tilt recorded with the wing flat, or nil.
  def imu_zero_at(time = nil)
    imu_zero_change_at(time)&.fetch("quaternion", nil)
  end

  def imu_zero_change_at(time = nil)
    return imu_zero_history.last unless time
    imu_zero_history.reverse.find { |change| Time.iso8601(change.fetch("effective_at")) <= time }
  end

  def record_imu_zero!(zero, user:, device_id: nil, firmware: nil)
    entry = { "quaternion" => zero&.fetch("quaternion"), "roll" => zero&.fetch("roll"), "pitch" => zero&.fetch("pitch"),
      "mount_profile" => imu_mount_profile, "device_id" => device_id, "firmware" => firmware,
      "user_id" => user&.id, "user_name" => user&.full_name, "effective_at" => Time.current.iso8601(6) }
    update!(imu_zero_history: imu_zero_history + [ entry.compact_blank.merge("quaternion" => entry["quaternion"]) ])
  end

  # A zero measured earlier by an onboard Display. Phones send theirs once online, in any order:
  # the mounting and the zero take their place in time, and the latest ones stay active.
  def record_measured_imu_zero!(quaternion, profile:, at:, user:, device_id:)
    with_lock do
      unless imu_mount_profile_at(at) == profile
        self.imu_mount_history = in_time_order(imu_mount_history + [ { "profile" => profile, "effective_at" => at.iso8601(6) } ])
        self.imu_mount_profile = imu_mount_history.last.fetch("profile")
      end
      angles = quaternion ? Imu::Mount.euler(quaternion).slice("roll", "pitch") : {}
      entry = angles.merge("quaternion" => quaternion, "mount_profile" => profile, "device_id" => device_id,
        "user_id" => user.id, "user_name" => user.full_name, "effective_at" => at.iso8601(6))
      self.imu_zero_history = in_time_order(imu_zero_history + [ entry ]) unless imu_zero_history.include?(entry)
      save!
    end
  end

  def selection_label
    controlled_fdr? ? display_name : "#{name} · #{identity_label}"
  end

  def wing?
    assembly_type == "Exowing"
  end

  def releasable?
    wing? && serviceability_state.in?(%w[in_preparation in_maintenance serviceable])
  end

  # What flies with this wing and is not serviceable: everything on the aircraft, at every level.
  # A part in an assembly is always fit, or it could not stay installed.
  def release_blockers
    aircraft = installations.active.first&.aircraft
    roots = aircraft ? aircraft.installations.active.where(installable_type: "Assembly").pluck(:installable_id) : [ id ]
    ids = Assembly.where(id: roots).flat_map { |root| [ root.id, *root.descendant_ids ] } - [ id ]
    Assembly.where(id: ids).where.not(serviceability_state: "serviceable").ordered.to_a
  end

  # An Exowing assembly that flies under another one is a section of the wing. Only the wing is released.
  def wing_section?
    return false unless wing?
    return true if parent_id.present?

    aircraft = installations.active.first&.aircraft
    aircraft.present? && aircraft.installed_wing != self
  end

  def apply_release!(release)
    raise ArgumentError unless release.persisted? && release.assembly_id == id && releasable? && release_blockers.empty?

    self.serviceability_state = "serviceable"
    self.updated_at = Time.current
    save!(context: :wing_release)
  end

  def serviceability_options
    SERVICEABILITY_STATES.reject do |state|
      (state == "in_maintenance" && !wing?) ||
        (state == "serviceable" && serviceability_state_in_database != "serviceable" && wing? && !wing_section?)
    end
  end

  # A wing is only serviceable while its signed release holds.
  def displayed_serviceability
    return serviceability_state unless serviceability_state == "serviceable" && wing? && !wing_section?

    release = wing_releases.order(released_at: :desc, id: :desc).first
    release&.flight_operation&.current_release(installed: self) ? "serviceable" : "release_required"
  end

  def serviceability_label
    displayed_serviceability.humanize
  end

  def assembly_method_label
    ASSEMBLY_METHODS[assembly_method]
  end

  def functional_configuration
    fdr_functional_configuration&.label
  end

  def controlled_fdr?
    assembly_type == "ExoFDR"
  end

  def snapshot_part_numbers
    Part.joins(:active_part_installation).where(part_installations: { assembly_id: [ id, *descendant_ids ] }).pluck(:internal_number)
  end

  def deletion_blockers
    [].tap do |blockers|
      blockers << "a parent assembly" if parent_id.present?
      blockers << "part installation history" if part_installations.exists?
      blockers << "subassemblies" if children.exists?
      blockers << "installation history" if installations.exists?
      blockers << "board installation history" if fdr_board_installations.exists?
      blockers << "system membership history" if system_memberships.exists? || module_memberships.exists?
      blockers << "flight history" if flights.exists?
      blockers << "wing returns" if wing_returns.exists?
      blockers << "wing releases" if wing_releases.exists?
    end
  end

  private

  def synchronize_mounted_part_retirement
    if serviceability_state == "retired"
      parts.each { |part| part.update!(state: "retired") }
    elsif serviceability_state_before_last_save == "retired"
      parts.where(state: "retired").each { |part| part.update!(state: "installed") }
    end
  end

  def imu_mount_change_at(time)
    return imu_mount_history.last unless time
    imu_mount_history.reverse.find { |change| Time.iso8601(change.fetch("effective_at")) <= time }
  end

  def in_time_order(history)
    history.each_with_index.sort_by { |change, index| [ Time.iso8601(change.fetch("effective_at")), index ] }.map(&:first)
  end

  def record_imu_mount_change
    return if !will_save_change_to_imu_mount_profile? || will_save_change_to_imu_mount_history?
    effective_at = Time.current.iso8601(6)
    self.imu_mount_history = imu_mount_history + [ { "profile" => imu_mount_profile, "effective_at" => effective_at } ]
    # A zero belongs to the mounting it was measured in.
    self.imu_zero_history = imu_zero_history + [ { "quaternion" => nil, "mount_profile" => imu_mount_profile, "effective_at" => effective_at } ] if imu_zero_at
  end

  def assign_exofdr_serial_number
    return unless controlled_fdr?

    # Serialize issuance with catalogue edits so a used baseline cannot change concurrently.
    fdr_functional_configuration.lock!
    # The Lite product generation is independent of the functional configuration.
    prefix = if fdr_component_type == "LITE"
      "EXOFDR-LITE-V1"
    else
      "EXOFDR-#{functional_configuration}-#{fdr_component_type.presence || assembly_method}"
    end
    self.serial_number = format("%s-%02d", prefix, IdentifierSequence.next_value!(prefix))
    if serial_number.bytesize > 29
      errors.add(:serial_number, "exceeds the device identity capacity")
      throw(:abort)
    end
    self.name = serial_number
  end

  def exofdr_serial_number_is_generated
    return unless controlled_fdr? && serial_number.present?
    errors.add(:serial_number, "is assigned automatically")
  end

  def configuration_is_immutable
    %w[assembly_type fdr_functional_configuration_id assembly_method fdr_component_type].each do |attribute|
      errors.add(attribute, "cannot be changed; retire this assembly and create a new one") if will_save_change_to_attribute?(attribute)
    end
    errors.add(:name, "is the generated serial number and cannot be changed") if controlled_fdr? && will_save_change_to_name?
  end

  def prevent_deletion_with_references
    blockers = deletion_blockers
    return if blockers.empty?

    errors.add(:base, "Cannot delete this assembly because it has #{blockers.to_sentence}. Retire the assembly instead to preserve traceability.")
    throw(:abort)
  end

  def retirement_requires_detachment
    if serviceability_state == "retired" && (parent_id.present? || installations.active.exists?)
      errors.add(:serviceability_state, "requires removal from the aircraft and parent assembly before retirement")
    end
    if will_save_change_to_parent_id? && parent&.serviceability_state == "retired"
      errors.add(:parent, "cannot be retired")
    end
  end

  def serial_number_is_immutable
    return unless serial_number_in_database.present? && will_save_change_to_serial_number?

    errors.add(:serial_number, "cannot be changed")
  end

  def parent_does_not_create_cycle
    return if parent.nil?

    errors.add(:parent, "cannot be the assembly itself") if parent == self
    errors.add(:parent, "cannot be one of its descendants") if persisted? && descendant_ids.include?(parent_id)
  end

  def parent_does_not_conflict_with_aircraft_installation
    return unless parent_id.present? && installations.active.exists?

    errors.add(:parent, "cannot be set while the assembly is installed on an aircraft")
  end

  def serviceable_assembly_has_controlled_identity
    if serviceability_state == "in_maintenance" && !wing?
      errors.add(:serviceability_state, "is reserved for Exowing maintenance")
    end
    return unless serviceability_state == "serviceable"

    if wing? && will_save_change_to_serviceability_state? && validation_context != :wing_release && !wing_section?
      errors.add(:serviceability_state, "requires a signed release for service")
    end

    errors.add(:assembly_type, "must be selected before the assembly is serviceable") unless assembly_type.in?(ASSEMBLY_TYPES)
  end
end
