class Aircraft < ApplicationRecord
  TYPES = %w[Exowing Parachute Wingsuit Airplane Other].freeze

  has_many :wing_releases, dependent: :restrict_with_error
  has_many :wing_returns, dependent: :restrict_with_error
  has_many :installations, dependent: :restrict_with_error
  has_many :flights, dependent: :restrict_with_error
  has_many :flight_imports, dependent: :nullify
  has_many :flight_operations, dependent: :restrict_with_error

  normalizes :registration, with: ->(value) { value.to_s.strip.upcase }

  validates :aircraft_type, inclusion: { in: TYPES }
  validate :preserve_campaign_type, on: :update
  validates :registration, :name, presence: true
  validates :registration, uniqueness: true

  scope :active, -> { where(active: true) }
  scope :with_exowing, -> { where(aircraft_type: "Exowing") }
  scope :ordered, -> { order(:registration) }

  # The ExoFDR an aircraft carries is the recorder of its flights; the latest installation wins.
  def self.installed_fdr_names
    Installation.active.where(installable_type: "Assembly", installable_id: Assembly.recorders.select(:id))
      .recent.includes(:installable).each_with_object({}) { |installation, names| names[installation.aircraft_id.to_s] ||= installation.installable.display_name }
  end

  def exowing?
    aircraft_type == "Exowing"
  end

  def releasable?
    active? && exowing? && installed_assemblies.where(fdr_functional_configuration_id: nil).exists?
  end

  def installed_assemblies
    roots = installations.active.where(installable_type: "Assembly").pluck(:installable_id)
    ids = Assembly.where(id: roots).flat_map { |root| [ root.id, *root.descendant_ids ] }
    Assembly.where(id: ids)
  end

  def release_blockers
    installed_assemblies.where.not(serviceability_state: "serviceable").ordered.to_a
  end

  def configuration_digest
    assemblies = installed_assemblies
    Digest::SHA256.hexdigest([
      id, installations.active.order(:id).pluck(:id, :installable_type, :installable_id),
      assemblies.order(:id).pluck(:id, :parent_id, :serviceability_state, :updated_at).map do |assembly_id, parent_id, state, updated|
        [ assembly_id, parent_id, state, updated.utc.iso8601(6) ]
      end,
      PartInstallation.active.where(assembly_id: assemblies).order(:id).pluck(:id, :assembly_id, :part_id)
    ].to_json)
  end

  def displayed_serviceability
    return "unavailable" unless active?
    return "in_maintenance" unless releasable?

    release = wing_releases.order(released_at: :desc, id: :desc).first
    return "serviceable" if release&.flight_operation&.current_release(installed: self)
    returns = release ? wing_returns.where("returned_at >= ?", release.released_at) : wing_returns
    return "in_maintenance" if returns.exists? || release_blockers.any?

    "release_required"
  end

  def installed_fdr
    Assembly.recorders.joins(:installations).merge(installations.active.recent).first
  end

  # The board of the onboard Display, anywhere in the assemblies the aircraft carries.
  def installed_display
    installed_assemblies.recorders.where(fdr_component_type: "DISPLAY").order(id: :desc).filter_map(&:embedded_controller).first
  end

  def display_name
    [ name, registration ].compact_blank.join(" · ")
  end

  def active_installations
    installations.active.includes(:installable)
  end

  def configuration_snapshot(at: nil)
    recorded_installations = at ? installations.covering(at).includes(:installable) : active_installations
    {
      "aircraft" => { "registration" => registration, "name" => name, "aircraft_type" => aircraft_type },
      "effective_at" => at&.iso8601,
      "history_limitations" => at ? [ "Aircraft and asset metadata reflect the time of capture." ] : [],
      "installations" => recorded_installations.map do |installation|
        installable = installation.installable
        asset_snapshot = installable.is_a?(Assembly) ? installable.snapshot(at:) : installable.snapshot
        {
          "type" => installation.installable_type,
          "installed_at" => installation.installed_at.iso8601,
          "asset" => asset_snapshot
        }
      end
    }
  end

  def deletion_blockers
    [].tap do |blockers|
      blockers << "wing releases" if wing_releases.exists?
      blockers << "wing returns" if wing_returns.exists?
      blockers << "flight history" if flights.exists?
      blockers << "installation history" if installations.exists?
      blockers << "flight operations" if flight_operations.exists?
    end
  end

  private

  def preserve_campaign_type
    return unless will_save_change_to_aircraft_type? && aircraft_type_in_database == "Exowing"
    return unless flight_operations.exists? || wing_releases.exists? || wing_returns.exists?

    errors.add(:aircraft_type, "cannot change while campaign or service records exist")
  end
end
