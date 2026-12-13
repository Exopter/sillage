require "test_helper"

class Core::CertificationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:julien)
    @member = users(:member)
    @path = core_user_certifications_path(@member)
  end

  test "an admin can grant, revoke and regrant without changing access or losing history" do
    sign_in_as_admin @admin
    get @path
    assert_response :success
    assert_select "button[aria-label^='Grant ']", count: 6
    assert_equal %w[admin operator user], User::ROLES
    assert_equal [ "Parachute Verificator", "Test Pilot", "Operator", "Exowing Verificator", "Exowing Engineer", "Onboard Systems Engineer" ], UserCertification::CATALOG.values
    UserCertification::CATALOG.each_key { |code| post @path, params: { code: } }
    post @path, params: { code: "test_pilot" }
    assert_equal 6, @member.user_certifications.count
    assert @member.certified?(:test_pilot)
    assert_not @member.reload.operations_access?
    assert_equal "user", @member.role
    grant = @member.active_certifications.find_by!(code: "test_pilot")
    assert_equal @admin, grant.granted_by
    delete core_user_certification_path(users(:operator), grant)
    assert_response :not_found
    delete core_user_certification_path(@member, grant)
    assert_equal @admin, grant.reload.revoked_by
    assert_not @member.reload.certified?(:test_pilot)
    post @path, params: { code: "test_pilot" }
    assert_equal 7, @member.user_certifications.count
    assert_equal 6, @member.active_certifications.count
    get @path
    assert_includes response.body, "Revoked by"
    post @path, params: { code: "chief_pilot" }
    assert_response :unprocessable_entity
  end

  test "operators and members cannot award certifications even to themselves" do
    grant = @member.user_certifications.create!(code: "test_pilot", granted_by: @admin)
    @member.complete_membership_welcome!
    sign_in_as @member
    get profile_path
    assert_response :success
    assert_select "#profile-certifications", text: "Certifications"
    assert_includes response.body, "Test Pilot"
    patch profile_path, params: { user: { first_name: "Ada", certifications: [ "exowing_engineer" ] } }
    post @path, params: { code: "exowing_engineer" }
    assert_response :forbidden
    @member.update!(role: "operator")
    get @path
    assert_response :forbidden
    post @path, params: { code: "exowing_engineer" }
    assert_response :forbidden
    delete core_user_certification_path(@member, grant)
    assert_response :forbidden
    assert_equal [ "test_pilot" ], @member.active_certifications.pluck(:code)
    assert_raises(ActiveRecord::RecordInvalid) { grant.revoke!(@member) }
    assert_raises(ActiveRecord::RecordInvalid) { @member.user_certifications.create!(code: "exowing_engineer", granted_by: @member) }
  end
end
