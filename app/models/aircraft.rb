class Aircraft < ApplicationRecord
  has_many :installations, dependent: :restrict_with_error
  has_many :flights, dependent: :restrict_with_error
  has_many :flight_imports, dependent: :nullify
  has_many :flight_operations, dependent: :restrict_with_error

  normalizes :registration, with: ->(value) { value.to_s.strip.upcase }

  validates :registration, :name, presence: true
  validates :registration, uniqueness: true

  scope :active, -> { where(active: true) }
  scope :with_exowing, -> {
    where(id: Installation.active.where(installable_type: "Assembly",
      installable_id: Assembly.where(assembly_type: "Exowing").select(:id)).select(:aircraft_id))
  }
  scope :ordered, -> { order(:registration) }

  # The ExoFDR an aircraft carries is the recorder of its flights; the latest installation wins.
  def self.installed_fdr_names
    Installation.active.where(installable_type: "Assembly", installable_id: Assembly.where(assembly_type: "ExoFDR").select(:id))
      .recent.includes(:installable).each_with_object({}) { |installation, names| names[installation.aircraft_id.to_s] ||= installation.installable.display_name }
  end

  def installed_wing(at: nil)
    history = at ? installations.covering(at) : installations.active
    Assembly.where(assembly_type: "Exowing").joins(:installations).merge(history.recent).first
  end

  def installed_fdr
    Assembly.where(assembly_type: "ExoFDR").joins(:installations).merge(installations.active.recent).first
  end

  # The board of the onboard Display, anywhere in the assemblies the aircraft carries.
  def installed_display
    roots = Assembly.where(id: installations.active.where(installable_type: "Assembly").select(:installable_id))
    ids = roots.flat_map { |root| [ root.id, *root.descendant_ids ] }
    Assembly.where(id: ids, assembly_type: "ExoFDR", fdr_component_type: "DISPLAY").order(id: :desc).filter_map(&:embedded_controller).first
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
      "aircraft" => { "registration" => registration, "name" => name },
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
      blockers << "flight history" if flights.exists?
      blockers << "installation history" if installations.exists?
      blockers << "flight operations" if flight_operations.exists?
    end
  end
end
