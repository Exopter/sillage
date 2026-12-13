require "test_helper"

class ChecklistConfigurationsControllerTest < ActionDispatch::IntegrationTest
  test "save is the default action and only existing items offer confirmed removal" do
    sign_in_as_admin users(:julien)
    get checklist_configuration_path(phase: "phase_0", item: "0.weather")
    assert_select ".checklist-editor-actions input[type=submit][value=Save]:first-child + a + button[name=remove][data-turbo-confirm][aria-label='Remove item']:last-child svg"
    get checklist_configuration_path(phase: "phase_0", item: "new")
    assert_select ".checklist-editor-actions input[type=submit][value=Save]:first-child + a:last-child"
    assert_select "button[name=remove]", count: 0
  end

  test "an admin can move a manual item without editing its contents or older operations" do
    sign_in_as_admin users(:julien)
    before = ChecklistVersion.current.phase("phase_00")["items"]
    path = checklist_configuration_path
    get path
    assert_select ".checklist-sort-handle", count: before.size
    move = { phase: "phase_00", revision: "baseline", item: before.first["id"], position: 3 }
    patch path, params: move, as: :json
    assert_response :success
    assert_equal ChecklistVersion.drafts.sole.revision, response.parsed_body["revision"]
    assert_equal checklist_configuration_path(phase: "phase_00", version: "draft"), response.parsed_body["draft_url"]
    assert_equal before, ChecklistVersion.current.phase("phase_00")["items"]
    assert_equal [ before[1], before[2], before.first, *before.drop(3) ], ChecklistVersion.drafts.sole.phase("phase_00")["items"]
    patch path, params: move, as: :json
    assert_response :conflict
    assert_equal 1, ChecklistVersion.count
  end

  test "admins can move supervised items across manual items while the content stays fixed" do
    path = checklist_configuration_path
    move = { phase: "flight_1", revision: "baseline", item: "park.wing", position: 3 }
    sign_in_as_admin users(:julien)
    get path, params: { phase: "flight_1" }
    assert_select "li[data-item='park.wing'] button.checklist-sort-handle"
    assert_select "li[data-item='park.wing'] a", count: 0
    items = ChecklistVersion.current.phase("flight_1")["items"]
    patch path, params: move.merge(position: 0), as: :json
    assert_response :bad_request
    patch path, params: move.merge(item: "unknown"), as: :json
    assert_response :not_found
    patch path, params: move, as: :json
    assert_response :success
    assert_equal [ items[1], items[2], items[0] ], ChecklistVersion.drafts.sole.phase("flight_1")["items"].first(3)
  end

  test "only an editor can see, publish or discard a draft" do
    draft = ChecklistVersion.create!(phases: ChecklistVersion.baseline.phases, base_label: "V0.5")
    user = users(:operator)
    user.update!(role: "operator")
    sign_in_as user
    get checklist_configuration_path
    assert_select "#checklist-version option[value=draft]", count: 0
    get checklist_configuration_path(version: "draft")
    assert_response :forbidden
    data = { phase: "phase_0", revision: draft.revision, number: "1.0" }
    post publish_checklist_configuration_path, params: data
    assert_response :forbidden
    delete discard_checklist_configuration_path, params: data
    assert_response :forbidden
    sign_in_as_admin users(:julien)
    delete discard_checklist_configuration_path, params: data
    assert_empty ChecklistVersion.all
  end

  test "section boundaries survive new items, moves, renames and removing a heading" do
    sign_in_as_admin users(:julien)
    path = checklist_configuration_path
    phase = "phase_0"
    original = ChecklistVersion.current.phase(phase)["items"]
    get path, params: { phase:, section: "new" }
    assert_select "input[name=title]"
    assert_select "select[name=position] option[selected]", text: "End of phase"
    values = { phase:, revision: "baseline", section: "new", title: "Morning", position: 2 }
    patch path, params: values.merge(title: " ")
    assert_response :unprocessable_entity
    assert_empty ChecklistVersion.drafts
    patch path, params: values
    draft = ChecklistVersion.drafts.sole
    section = draft.phase(phase)["sections"].sole["id"]
    get path, params: { version: "draft", phase:, section: }
    assert_select "input[name=title][value=Morning]"
    assert_select "button[name=remove][data-turbo-confirm]"
    patch path, params: values.merge(section:, title: "Daily checks", revision: draft.revision)
    assert_equal "Daily checks", draft.reload.phase(phase)["items"].second["group"]
    get path, params: { version: "draft", phase:, item: "new" }
    assert_select "select[name=row_position] optgroup[label='Daily checks']"
    patch path, params: { phase:, revision: draft.revision, item: "new", title: "Test", owner: "pilot", row_position: 3 }
    assert_equal "Daily checks", draft.reload.phase(phase)["items"].second["group"]
    patch path, params: { phase:, revision: draft.revision, item: original.first["id"], position: 2, with_headings: true }, as: :json
    assert_response :success
    assert_equal "Daily checks", draft.reload.phase(phase)["items"].first["group"]
    ids = draft.phase(phase)["items"].pluck("id")
    patch path, params: values.merge(section:, revision: draft.revision, remove: "1")
    assert_empty draft.reload.phase(phase)["sections"]
    assert_equal ids, draft.phase(phase)["items"].pluck("id")
    assert_nil draft.phase(phase)["items"].first["group"]
    assert_equal original, ChecklistVersion.current.phase(phase)["items"]
  end

  test "a flight section carries its Display activation through later edits" do
    sign_in_as_admin users(:julien)
    path = checklist_configuration_path
    phase = "flight_2"
    get path, params: { phase: "phase_0", section: "new" }
    assert_select "select[name=trigger_type]", count: 0
    get path, params: { phase:, section: "new" }
    assert_select "select[name=trigger_type] option[selected]", count: 0
    values = { phase:, revision: "baseline", section: "new", title: "2.3 – Drop", position: 1, trigger_type: "flight_level" }
    [ "", "FL110", "5", "110.5", "900" ].each do |trigger_value|
      patch path, params: values.merge(trigger_value:)
      assert_response :unprocessable_entity
    end
    patch path, params: values.merge(trigger_type: "pressure", trigger_value: "110")
    assert_response :unprocessable_entity
    patch path, params: values.merge(phase: "phase_0", trigger_value: "110")
    assert_response :unprocessable_entity
    assert_empty ChecklistVersion.drafts

    patch path, params: values.merge(trigger_value: "110")
    draft = ChecklistVersion.drafts.sole
    find = -> { draft.reload.phase(phase)["sections"].find { |entry| entry["title"].start_with?("2.3") } }
    expected = { "type" => "flight_level", "value" => 110 }
    assert_equal expected, find.call["trigger"]
    section = find.call["id"]
    get path, params: { version: "draft", phase:, section: }
    assert_select "select[name=trigger_type] option[selected][value=flight_level]"
    assert_select "input[name=trigger_value][value='110']"
    get path, params: { version: "draft", phase: }
    assert_select "li[data-section='#{section}']", text: /FL110/

    patch path, params: { phase:, revision: draft.revision, item: "new", title: "Test", owner: "pilot", row_position: 2 }
    assert_equal expected, find.call["trigger"]
    patch path, params: { phase:, revision: draft.revision, section:, title: "2.3 – Renamed", position: 1 }
    assert_equal expected, find.call["trigger"]
    patch path, params: { phase:, revision: draft.revision, section:, title: "2.3 – Renamed", position: 1, trigger_type: "", trigger_value: "110" }
    assert_not find.call.key?("trigger")
  end

  test "saving an unchanged imported heading keeps the published view" do
    sign_in_as_admin users(:julien)
    load Rails.root.join("db/seeds/exowing_v06_fr.rb")
    version = ChecklistVersion.current
    phase = "flight_1"
    item = version.phase(phase)["items"].first
    patch checklist_configuration_path, params: { phase:, revision: version.revision, section: item["id"], title: item["group"], position: 1 }
    assert_redirected_to checklist_configuration_path(phase:)
    assert_empty ChecklistVersion.drafts
  end

  test "empty sections are editable in drafts and read-only after publication" do
    sign_in_as_admin users(:julien)
    path = checklist_configuration_path
    phase = "debrief"
    patch path, params: { phase:, revision: "baseline", section: "new", title: "Review", position: 1 }
    draft = ChecklistVersion.drafts.sole
    get path, params: { phase:, version: "draft" }
    assert_select "h3 a", text: "Review"
    assert_select "li[data-item]", count: 0
    assert_select "a", text: "Add section"
    draft.publish!("1.1", users(:julien))
    get path, params: { phase:, version: draft.id }
    assert_select "h3", text: "Review"
    assert_select "h3 a", count: 0
    assert_select "a", text: "Add section", count: 0
  end

  test "operators cannot reorder any checklist" do
    path = checklist_configuration_path
    user = users(:operator)
    user.update!(role: "operator")
    sign_in_as user
    get path
    assert_select ".checklist-sort-handle", count: 0
    assert_select "a", text: "Add section", count: 0
    patch path, params: { phase: "phase_0", revision: "baseline", section: "new", title: "Test", position: 1 }
    assert_response :forbidden
    patch path, params: { phase: "flight_1", revision: "baseline", item: "park.wing", position: 4 }, as: :json
    assert_response :forbidden
    assert_empty ChecklistVersion.all
  end
end
