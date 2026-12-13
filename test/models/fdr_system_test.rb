require "test_helper"

class FdrSystemTest < ActiveSupport::TestCase
  def typed(role, version: 2, **attributes)
    Assembly.create!(assembly_type: "ExoFDR", fdr_component_type: role,
      fdr_functional_configuration: create_fdr_functional_configuration(version:), **attributes)
  end

  test "typed names have independent permanent sequences and systems are logical" do
    system = typed("SYSTEMS")
    main = typed("SEAT")
    assert_equal "EXOFDR-V2-SYSTEMS-01", system.serial_number
    assert_nil system.assembly_method
    assert_equal "EXOFDR-V2-SEAT-01", main.serial_number
    assert_equal "PCB", main.assembly_method
    assert_equal "EXOFDR-V2-SEAT-02", typed("SEAT").serial_number
    assert_equal "EXOFDR-V3-SEAT-01", typed("SEAT", version: 3).serial_number
    assert_equal "EXOFDR-LITE-V1-01", typed("LITE").serial_number
    assert_equal "EXOFDR-LITE-V1-02", typed("LITE", version: 3).serial_number
    assert_not main.update(fdr_component_type: "CENTRAL")
    assert_not main.reload.update(serial_number: "EXOFDR-V2-SEAT-99")
  end

  test "invalid type method and version do not issue a serial" do
    [ [ "SYSTEM", 2, nil ], [ "SEAT", 1, "PCB" ], [ "LITE", 2, "PERF" ], [ nil, 2, "PCB" ], [ "SYSTEMS", 2, "PCB" ] ].each do |role, version, method|
      configuration = create_fdr_functional_configuration(version:)
      assert_no_difference -> { IdentifierSequence.count } do
        assembly = Assembly.new(assembly_type: "ExoFDR", fdr_component_type: role,
          fdr_functional_configuration: configuration, assembly_method: method)
        assert_not assembly.save
      end
    end
  end

  test "module moves preserve identity and historical membership and aircraft" do
    first = typed("SYSTEMS")
    second = typed("SYSTEMS")
    main = typed("SEAT")
    board = EmbeddedController.create!(device_id: "ECU-A172E0")
    origin = Time.current.change(usec: 0)
    travel_to(origin) do
      FdrIdentity::BindBoard.new(assembly: main, controller: board).call
      main.update!(parent: first)
      Installation.create!(installable: first, aircraft: aircraft(:pilatus), installed_at: Time.current)
    end
    travel_to(origin + 1.hour) { main.update!(parent: second) }
    assert_equal "EXOFDR-V2-SEAT-01", main.serial_number
    assert_equal first, main.fdr_system_at(origin + 30.minutes)
    assert_equal second, main.fdr_system_at(origin + 1.hour)
    assert_equal aircraft(:pilatus), board.installation_at(origin + 30.minutes).aircraft
    assert_nil board.installation_at(origin + 1.hour)
    assert_equal first.serial_number, board.recorder_identity(at: origin + 30.minutes).dig(:assembly, :system, :serial_number)
    assert_equal second.serial_number, board.recorder_identity.dig(:assembly, :system, :serial_number)
    assert_equal [ main.serial_number ], first.snapshot(at: origin + 30.minutes).fetch("assemblies").map { |item| item.fetch("serial_number") }
    assert_empty first.snapshot(at: origin + 1.hour).fetch("assemblies")
    assert_equal board.device_id, first.snapshot(at: origin + 30.minutes).dig("assemblies", 0, "board_device_id")
    travel_to(origin + 2.hours) { main.update!(parent: nil) }
    assert_nil main.fdr_system_at
    assert_equal second, main.fdr_system_at(origin + 90.minutes)
    assert_equal 2, main.module_memberships.count
    assert_not main.module_memberships.recent.first.update(removed_at: nil)
  end

  test "database rejects missing physical construction metadata" do
    main = typed("SEAT")
    assert_raises(ActiveRecord::StatementInvalid) do
      Assembly.transaction(requires_new: true) { main.update_columns(assembly_method: nil) }
    end
    assert_equal "PCB", main.reload.assembly_method
  end

  test "systems reject duplicate roles nested systems lite and direct parts or boards" do
    system = typed("SYSTEMS")
    main = typed("SEAT", parent: system)
    assert_not typed("SEAT").update(parent: system)
    assert_not typed("LITE").update(parent: system)
    assert_not typed("SYSTEMS").update(parent: system)
    assert_not typed("CENTRAL").update(parent: main)
    assert_not typed("DISPLAY").update(parent: create_exofdr_assembly)
    assert_not system.update(serviceability_state: "retired")
    assert_not FdrBoardInstallation.new(assembly: system, embedded_controller: EmbeddedController.create!(device_id: "ECU-F00D01"), installed_at: Time.current).valid?
    function = Function.find_or_create_by!(code: "BATTERY") { |item| item.name = "Battery" }
    part = Part.create!(function:, model: "Pack")
    assert_raises(ActiveRecord::RecordInvalid) { part.install_in!(system) }
    assert_nil part.reload.assembly
  end

  test "a system holds several Battery Packs beside its single modules" do
    system = typed("SYSTEMS")
    seat = typed("SEAT", parent: system)
    packs = 2.times.map { typed("PACK", parent: system) }
    assert_equal %w[EXOFDR-V2-PACK-01 EXOFDR-V2-PACK-02], packs.map(&:serial_number)
    assert_equal "Battery Pack", packs.first.fdr_component_label
    assert_equal [ *packs, seat ], system.reload.fdr_modules_at
    assert_equal 3, system.system_memberships.active.count
    assert_equal [ *packs, seat ], system.fdr_modules_at(Time.current)
    assert_not typed("SEAT").update(parent: system)
    assert_raises(ActiveRecord::RecordNotUnique) do
      FdrSystemMembership.transaction(requires_new: true) do
        system.system_memberships.create!(module_assembly: typed("SEAT"), component_type: "SEAT", installed_at: Time.current)
      end
    end
    board = EmbeddedController.create!(device_id: "ECU-30EDA05635A4")
    FdrIdentity::BindBoard.new(assembly: packs.first, controller: board).call
    setup = Forge::ModuleSetup.new(assembly: packs.first, controller: board)
    assert_equal "Ready", setup.summary
    packs.first.update!(parent: nil)
    assert_equal [ packs.last, seat ], system.reload.fdr_modules_at
  end

  test "bench modules and lite need no system and signed names identify the device" do
    %w[SEAT CENTRAL AIRSPEED DISPLAY LITE].each_with_index do |role, index|
      mod = typed(role)
      board = EmbeddedController.create!(device_id: format("ECU-%012X", index + 1))
      FdrIdentity::BindBoard.new(assembly: mod, controller: board).call
      board.ensure_fdr_auth_key!
      payload = FdrIdentity::NameProvisioning.payload(board)
      assert_equal mod.serial_number, [ payload.fetch(:command) ].pack("H*").unpack("CQ<a32").last.delete("\0")
      assert_nil board.recorder_identity.dig(:assembly, :system)
      assert_nil board.aircraft
    end
  end

  test "existing identities remain valid and are not renamed" do
    lite = typed("LITE")
    lite.update_columns(name: "EXOFDR-V2-LITE-01", serial_number: "EXOFDR-V2-LITE-01")
    lite.reload.update!(notes: "Existing Lite unit")
    assert_equal "EXOFDR-V2-LITE-01", lite.reload.serial_number

    legacy = create_exofdr_assembly
    serial = legacy.serial_number
    legacy.update!(notes: "Existing unit")
    assert_equal serial, legacy.reload.serial_number
    assert_nil legacy.fdr_component_type
    assert_not legacy.update(fdr_component_type: "SEAT")
  end
end
