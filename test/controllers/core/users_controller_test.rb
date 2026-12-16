require "test_helper"

class Core::UsersControllerTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  test "requires admin access" do
    sign_in_as users(:operator)

    get core_users_path

    assert_response :forbidden
    get root_path
    assert_select ".sillage-core-link", count: 0
  end

  test "lists users for admins" do
    sign_in_as users(:julien)

    get core_users_path

    assert_response :success
    assert_select "h1", "Users"
    assert_select ".core-user-row", minimum: 3
    assert_select ".sillage-core-link[href='#{core_path}']", text: "Core", count: 1
    assert_select ".exds-page-header a[href='#{new_core_user_path}']", text: "Invite user"
    assert_select "form[action='#{core_users_path}'] input[name='user[email_address]']", count: 0
  end

  test "the directory distinguishes Operations access from Operator certification" do
    admin = users(:julien)
    sign_in_as admin
    account = users(:operator)
    account.update!(role: "operator")
    account.user_certifications.create!(code: "operator", granted_by: admin)

    get core_users_path
    assert_select ".core-directory-tools select", count: 3
    assert_select "option", text: "Operations"
    assert_select ".core-user-row[data-search*='#{account.email_address}']" do
      assert_select "td[data-value='Operations']", count: 1
      assert_select "td[data-value='Not required']"
      assert_select "a.core-cert-count[href='#{core_user_certifications_path(account)}']", text: "1"
      assert_select "template form[action='#{disable_core_user_path(account)}'][data-turbo-confirm]"
    end
    assert_select "form[action='#{disable_core_user_path(admin)}']", count: 0
    assert_select "form[action='#{resend_invitation_core_user_path(users(:invited))}']"

    get core_user_certifications_path(account)
    assert_select "header p", text: /Operations/
    assert_select "strong", text: "Operator"
  end

  test "the inspector offers actions that match the current account state" do
    sign_in_as users(:julien)
    account = users(:operator)
    account.update!(role: "admin", disabled_at: Time.current)
    account.enable_totp!(ROTP::Base32.random_base32)

    get core_users_path
    assert_select ".core-user-row[data-search*='#{account.email_address}']" do
      assert_select "td[data-value='Disabled']"
      assert_select "td[data-value='Enabled']"
      assert_select "form[action='#{enable_core_user_path(account)}']"
      assert_select "form[action='#{reset_two_factor_core_user_path(account)}'][data-turbo-confirm]"
      assert_select "form[action='#{disable_core_user_path(account)}']", count: 0
    end
  end

  test "shows the invitation form on its own page" do
    sign_in_as users(:julien)

    get new_core_user_path

    assert_response :success
    assert_select "h1", "Invite user"
    assert_select "form[action='#{core_users_path}'] input[name='user[email_address]']"
    assert_select "select[name='user[role]'] option[value='operator']", text: "Operations"
    assert_select ".exds-form-actions a[href='#{core_users_path}']", text: "Cancel"
  end

  test "invites operators from Core" do
    sign_in_as users(:julien)

    assert_enqueued_emails 1 do
      post core_users_path, params: {
        user: {
          email_address: "new.operator@exopter.com",
          role: "operator"
        }
      }
    end

    assert_redirected_to core_users_path
    assert_equal "operator", User.find_by!(email_address: "new.operator@exopter.com").role
  end

  test "the account dropdown saves multiple certifications and preserves unchanged grants" do
    admin = users(:julien)
    sign_in_as admin
    user = users(:operator)
    get edit_core_user_path(user)
    assert_select "section[aria-labelledby=core-user-account] details input[type=checkbox]", count: 6
    assert_select "header a[href=?]", core_user_certifications_path(user), count: 0

    save = ->(codes) { patch core_user_path(user), params: { user: { role: "user", certification_codes: [ "", *codes ] } } }
    save.call(%w[test_pilot exowing_engineer])
    assert_redirected_to core_users_path
    get edit_core_user_path(user)
    assert_select "details input[checked]", count: 2
    pilot = user.active_certifications.find_by!(code: "test_pilot")
    save.call(%w[exowing_engineer parachute_verificator])
    assert_equal admin, pilot.reload.revoked_by
    assert_equal 3, user.user_certifications.count
    save.call(%w[unknown])
    assert_response :bad_request
    assert_equal 2, user.active_certifications.count
    save.call([])
    assert_empty user.active_certifications.reload
  end

  test "account validation and admin access protect the certification selection" do
    user = users(:operator)
    patch_data = { user: { role: "user", certification_codes: [ "test_pilot" ] } }
    sign_in_as user
    patch core_user_path(user), params: patch_data
    assert_response :forbidden
    sign_in_as users(:julien)
    patch core_user_path(user), params: { user: patch_data[:user].merge(membership_tier: "unknown") }
    assert_response :unprocessable_entity
    assert_select "#certification_test_pilot[checked]"
    assert_empty user.active_certifications
  end

  test "assigns the Operations role to an existing user" do
    sign_in_as users(:julien)
    user = users(:operator)

    get edit_core_user_path(user)
    assert_select "select[name='user[role]'] option[value='operator']", text: "Operations"
    patch core_user_path(user), params: { user: { role: "operator" } }

    assert_redirected_to core_users_path
    assert_equal "operator", user.reload.role
  end

  test "invites Flight Club members with a name, a rank and a member number" do
    sign_in_as users(:julien)

    assert_enqueued_emails 1 do
      post core_users_path, params: {
        user: { email_address: "new.member@example.com", role: "user", first_name: "Noor", last_name: "Vance", membership_tier: "trailblazer" }
      }
    end

    member = User.find_by!(email_address: "new.member@example.com")
    assert_equal [ "Noor Vance", "trailblazer" ], [ member.full_name, member.membership_tier ]
    assert member.member_number
    get core_users_path
    assert_select ".status-pill", text: "Trailblazer"
  end

  test "a membership without a name is refused" do
    sign_in_as users(:julien)

    assert_no_enqueued_emails do
      post core_users_path, params: { user: { email_address: "nameless@example.com", role: "user", membership_tier: "pioneer" } }
    end

    assert_response :unprocessable_entity
  end

  test "updates roles and resets two-factor authentication" do
    admin = users(:julien)
    user = users(:operator)
    sign_in_as admin
    user.enable_totp!(ROTP::Base32.random_base32)

    patch core_user_path(user), params: { user: { role: "admin" } }

    assert_redirected_to core_users_path
    assert user.reload.admin?

    patch reset_two_factor_core_user_path(user)

    assert_redirected_to core_users_path
    assert_not user.reload.totp_configured?
  end

  test "an admin edits a pilot's wing settings" do
    pilot = users(:member)
    sign_in_as users(:julien)

    get edit_core_user_path(pilot)
    assert_response :success
    assert_select "form[action='#{core_user_path(pilot)}'] .core-panel", count: 2
    assert_select "input[name='user[weight_kg]']"
    assert_select "input[name='user[tunnel_speed_kmh]']"

    patch core_user_path(pilot), params: { user: { role: "user", first_name: "Elias", last_name: "Okafor", membership_tier: "explorer",
      weight_kg: "72.5", height_cm: "180", cg_setting: "3.5", tunnel_glide_ratio: "3.1", tunnel_speed_kmh: "170" } }
    assert_redirected_to core_users_path
    pilot.reload
    assert_equal [ BigDecimal("72.5"), 180, BigDecimal("3.5"), BigDecimal("3.1"), 170 ], User::WING_SETTINGS.map { |setting| pilot[setting] }
    stamped = pilot.wing_settings_updated_at
    assert stamped

    patch core_user_path(pilot), params: { user: { role: "user", tunnel_speed_kmh: "900" } }
    assert_response :unprocessable_entity
    assert_equal 170, pilot.reload.tunnel_speed_kmh

    patch core_user_path(pilot), params: { user: { role: "user", first_name: "Eli" } }
    assert_equal stamped, pilot.reload.wing_settings_updated_at
  end

  test "rejects an unsupported role" do
    sign_in_as users(:julien)

    patch core_user_path(users(:operator)), params: { user: { role: "owner" } }

    assert_response :unprocessable_entity
    assert_equal "user", users(:operator).reload.role
  end

  test "does not disable the current user" do
    admin = users(:julien)
    sign_in_as admin

    patch disable_core_user_path(admin)

    assert_redirected_to core_users_path
    assert_equal "You cannot disable your own account.", flash[:alert]
  end

  test "changes the sign-in address of the existing account and invalidates old reset links" do
    sign_in_as users(:julien)
    user = users(:operator)
    token = user.password_reset_token

    get edit_core_user_path(user)
    assert_select "input[type=email][name='user[email_address]'][value=?]", user.email_address

    assert_no_difference "User.count" do
      patch core_user_path(user), params: { user: { role: user.role, email_address: " Pilot@Example.com " } }
    end

    assert_redirected_to core_users_path
    assert_equal "pilot@example.com", user.reload.email_address
    assert user.authenticate("password123456")
    assert_nil User.find_by_password_reset_token(token)
    assert_equal user, User.find_by_password_reset_token(user.password_reset_token)
  end

  test "rejects invalid and duplicate email addresses without saving other changes" do
    sign_in_as users(:julien)
    user = users(:operator)

    [ "", "invalid-email", " JULIEN@EXOPTER.COM " ].each do |address|
      assert_no_changes -> { user.reload.attributes.slice("email_address", "role") } do
        patch core_user_path(user), params: { user: { role: "operator", email_address: address } }
        assert_response :unprocessable_entity
      end
    end
  end

  test "changing the default admin address keeps FDR uploads assigned to the admin" do
    admin = users(:julien)
    sign_in_as admin

    assert_no_difference "User.count" do
      patch core_user_path(admin), params: { user: { role: admin.role, email_address: "admin@example.com" } }
      assert_redirected_to core_users_path
      assert_equal admin, User.default_admin
    end
  end

  test "updating a pending invitation invalidates the link and allows resending to the new address" do
    sign_in_as users(:julien)
    user = users(:invited)
    token = user.invitation_token

    patch core_user_path(user), params: { user: { role: user.role, email_address: "pending@example.com" } }

    assert_redirected_to core_users_path
    assert_nil User.for_activation_token(token)
    assert_enqueued_email_with UserMailer, :invitation, args: [ user ] do
      post resend_invitation_core_user_path(user)
    end
    assert_equal "pending@example.com", user.reload.email_address
    assert_equal user, User.for_activation_token(user.invitation_token)
  end

  test "only an administrator can delete a different account" do
    user = users(:invited)
    sign_in_as users(:operator)
    assert_no_difference "User.count" do
      delete core_user_path(user)
      assert_response :forbidden
    end

    admin = users(:julien)
    sign_in_as admin
    get edit_core_user_path(admin)
    assert_select "#core-user-deletion", count: 0
    assert_no_difference "User.count" do
      delete core_user_path(admin)
      assert_redirected_to edit_core_user_path(admin)
    end

    assert_difference "User.count", -1 do
      delete core_user_path(user)
    end
    assert_response :see_other
    assert_redirected_to core_users_path
    assert_not User.exists?(user.id)
  end

  test "deletion revokes access and preserves operational references anonymously" do
    admin = users(:julien)
    user = users(:operator)
    sign_in_as admin
    certification = user.user_certifications.create!(code: "test_pilot", granted_by: admin)
    session = user.sessions.create!
    token = AppToken.issue!(user:).token
    email = user.email_address

    delete core_user_path(user)

    assert_redirected_to core_users_path
    assert_equal user.id, certification.reload.user_id
    assert user.reload.disabled?
    assert_nil user.password_digest
    assert_nil User.find_by(email_address: email)
    assert_not Session.exists?(session.id)
    assert_nil AppToken.authenticate(token)
    get core_users_path
    assert_select ".core-user-identity", text: /deleted\.invalid/, count: 0
    patch enable_core_user_path(user)
    assert_response :not_found
  end
end
