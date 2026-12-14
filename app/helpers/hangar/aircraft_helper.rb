module Hangar::AircraftHelper
  def hangar_asset_code(asset)
    asset.is_a?(Assembly) ? asset.identity_label : (asset.serial_number.presence || asset.internal_number)
  end

  def hangar_asset_name(asset)
    asset.display_name
  end

  def hangar_asset_kind(asset)
    return "Part" unless asset.is_a?(Assembly)
    return "ExoFDR" if asset.controlled_fdr?

    asset.parent_id? ? "Subassembly" : "Assembly"
  end

  def hangar_asset_status(asset)
    if asset.is_a?(Assembly) || asset.is_a?(Aircraft)
      return {
        "unavailable" => [ "unknown", "Unavailable" ],
        "in_preparation" => [ "pending", "In preparation" ],
        "in_maintenance" => [ "caution", "In maintenance" ],
        "serviceable" => [ "ready", "Serviceable" ],
        "release_required" => [ "caution", "Release required" ],
        "quarantined" => [ "caution", "Quarantined" ],
        "retired" => [ "unknown", "Retired" ]
      }.fetch(asset.displayed_serviceability)
    end

    case asset.state
    when "quarantined" then [ "caution", "Review flag" ]
    when "retired" then [ "unknown", "Retired" ]
    when "available" then [ "ready", "Available" ]
    else [ "ready", "Installed" ]
    end
  end

  def hangar_aircraft_status(aircraft)
    return hangar_asset_status(aircraft) if aircraft.exowing?

    aircraft.active? ? [ "ready", "Ready" ] : [ "unknown", "Unavailable" ]
  end

  def hangar_aircraft_summary(aircraft)
    installations = aircraft.installations.select(&:active?)
    assembly_count = installations.count { |installation| installation.installable.is_a?(Assembly) }
    direct_part_count = installations.count { |installation| installation.installable.is_a?(Part) }
    nested_part_count = installations.sum do |installation|
      installation.installable.is_a?(Assembly) ? installation.installable.snapshot_part_numbers.size : 0
    end
    fragments = []
    fragments << pluralize(assembly_count, "assembly") if assembly_count.positive?
    fragments << pluralize(direct_part_count + nested_part_count, "part") if (direct_part_count + nested_part_count).positive?
    fragments.presence&.join(" · ") || "No installed equipment"
  end

  # Picker rows for parts that are free to install.
  def hangar_part_options(parts, field:)
    parts.map do |part|
      { label: part.display_name, icon: "settings", where: "In stock", fields: { field => part.id },
        meta: [ part.function.name, ("S/N #{part.serial_number}" if part.serial_number.present?), part.internal_number ].compact.join(" \u00b7 ") }
    end
  end

  def hangar_assembly_options(assemblies, field:)
    assemblies.map do |assembly|
      { label: assembly.selection_label, icon: "layers", where: "In stock", fields: { field => assembly.id },
        meta: "Assembly \u00b7 #{pluralize(assembly.snapshot_part_numbers.size, "part")}" }
    end
  end
end
