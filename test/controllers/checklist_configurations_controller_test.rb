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

  test "operators cannot reorder any checklist" do
    path = checklist_configuration_path
    user = users(:operator)
    user.update!(role: "operator")
    sign_in_as user
    get path
    assert_select ".checklist-sort-handle", count: 0
    patch path, params: { phase: "flight_1", revision: "baseline", item: "park.wing", position: 4 }, as: :json
    assert_response :forbidden
    assert_empty ChecklistVersion.all
  end
end
