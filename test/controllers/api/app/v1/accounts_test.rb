require "test_helper"

module Api
  module App
    module V1
      class AccountsTest < ActionDispatch::IntegrationTest
        PASSWORD = "correct horse battery".freeze
        DEVICE_ID = "ECU-0A1B2C3D4E5F".freeze

        setup { Rails.cache.clear }

        test "registration requires the mailbox owner to choose a password" do
          user = request_registration
          assert_response :accepted
          assert_equal true, response.parsed_body.fetch("verification_required")
          assert_not response.parsed_body.key?("token")
          assert_nil user.password_digest
          assert_not user.active_for_authentication?
          assert_not User.available_as_pilot.exists?(user.id)
          assert_not User.available_for_sharing.exists?(user.id)
          assert_empty AppToken.all

          code = delivered_code(user)
          verify(user, code, password: "short")
          assert_response :unprocessable_entity
          assert_not user.reload.active_for_authentication?
          verify(user, code)
          assert_response :created
          assert AppToken.authenticate(response.parsed_body.fetch("token"))
          assert_equal user.email_address, response.parsed_body.dig("account", "email")
          assert user.reload.authenticate(PASSWORD)
          assert_nil user.email_code_issued_at
          assert_no_difference "AppToken.count" do
            verify(user, code)
            assert_response :unprocessable_entity
          end
        end

        test "code attempts are shared by web and app and resending cannot reset them" do
          freeze_time do
            user = request_registration
            code = delivered_code(user)
            wrong = code == "000000" ? "000001" : "000000"
            4.times { verify(user, wrong) }
            assert_equal code, delivered_code(user)
            post email_verification_path, params: { email: user.email_address, otp_code: wrong, password: PASSWORD }
            assert_response :unprocessable_entity
            verify(user, code)
            assert_response :unprocessable_entity
            assert_equal 5, user.reload.email_code_failures
            assert_nil user.registration_code_for_delivery
            travel 11.minutes
            verify(user, code)
            assert_response :unprocessable_entity
            fresh = delivered_code(user)
            get new_email_verification_path
            assert_select "input[autocomplete='one-time-code'][inputmode='numeric']"
            post email_verification_path, params: { email: user.email_address, otp_code: fresh, password: PASSWORD }
            assert_redirected_to new_session_path
            assert user.reload.active_for_authentication?
            assert_empty AppToken.all
          end
        end

        test "a code cannot activate another email or supersede an invitation" do
          user = request_registration
          code = delivered_code(user)
          verify(users(:invited), code)
          assert_response :unprocessable_entity
          User.invite!(email_address: user.email_address, role: "operator")
          verify(user, code)
          assert_response :unprocessable_entity
          assert_not user.reload.active_for_authentication?
          assert_empty AppToken.all
        end

        test "existing accounts and admin invitations keep their credentials" do
          [ users(:operator), users(:invited) ].each do |existing|
            assert_no_enqueued_jobs only: ActionMailer::MailDeliveryJob do
              post api_app_v1_registration_path, params: { email: existing.email_address, first_name: "A", last_name: "B" }, as: :json
            end
            assert_response :accepted
          end
          assert_nil users(:invited).reload.invitation_accepted_at
          assert_empty AppToken.all
        end

        test "a verification link expires and cannot accept a later admin invitation" do
          user = request_registration
          token = user.generate_token_for(:email_verification)
          travel 31.minutes do
            assert_nil User.for_activation_token(token)
          end
          User.invite!(email_address: user.email_address, role: "operator")
          assert_nil User.for_activation_token(token)
          assert_not user.reload.active_for_authentication?
        end

        test "a pending user can request another message and an older app cannot set the password" do
          user = request_registration
          assert_enqueued_emails 1 do
            post api_app_v1_registration_path, params: { email: user.email_address, password: PASSWORD }, as: :json
          end
          assert_response :unprocessable_entity
          assert_includes response.parsed_body.fetch("message"), "Check your email"
          assert_nil user.reload.password_digest
          assert_empty AppToken.all
        end

        test "sign-up reports every invalid field" do
          post api_app_v1_registration_path, params: { email: "not-an-email", first_name: " ", last_name: "" }, as: :json
          assert_response :unprocessable_entity
          assert_equal %w[email_address first_name last_name].sort, response.parsed_body["fields"].sort
        end

        test "deletion needs the password" do
          user = sign_up

          delete api_app_v1_account_path, params: { password: "wrong password" }, headers: bearer(@token), as: :json

          assert_response :unauthorized
          assert_equal "invalid_password", response.parsed_body["error"]
          assert user.reload.active_for_authentication?
        end

        test "deleting an account removes the user, its recorders and its sign-ins" do
          user = sign_up
          AppToken.issue!(user:)
          post api_app_v1_recorder_claims_path, params: { device_id: DEVICE_ID }, headers: bearer(@token), as: :json
          post confirm_api_app_v1_recorder_claim_path(response.parsed_body.fetch("claim_id")), params: { name: "Helmet" },
            headers: bearer(@token), as: :json
          assert_response :success
          controller = EmbeddedController.find_by!(device_id: DEVICE_ID)

          delete api_app_v1_account_path, params: { password: PASSWORD }, headers: bearer(@token), as: :json

          assert_response :no_content
          assert_not User.exists?(user.id)
          assert_empty AppToken.where(user_id: user.id)
          assert_nil controller.reload.fdr_auth_key
          assert controller.device_activities.where(event_type: "app_unlinked").exists?
          get api_app_v1_account_path, headers: bearer(@token), as: :json
          assert_response :unauthorized

          # The recorder can be linked to another account, and the address can sign up again.
          other = AppToken.issue!(user: users(:operator)).token
          post api_app_v1_recorder_claims_path, params: { device_id: DEVICE_ID }, headers: bearer(other), as: :json
          assert_response :created
          sign_up
        end

        test "an account named on another account's flight stays as an anonymous placeholder" do
          user = sign_up
          flight = flights(:one)
          flight.update_columns(pilot_id: user.id)
          own = flights(:two)
          own.update_columns(user_id: user.id, pilot_id: user.id)

          delete api_app_v1_account_path, params: { password: PASSWORD }, headers: bearer(@token), as: :json

          assert_response :no_content
          user.reload
          assert user.disabled?
          assert_equal "deleted-#{user.id}@deleted.invalid", user.email_address
          assert_nil user.first_name
          assert_nil user.password_digest
          assert_not user.active_for_authentication?
          assert_equal user.id, flight.reload.pilot_id
          assert_not Flight.exists?(own.id)
          assert_empty user.app_tokens
        end

        private

        def request_registration
          assert_enqueued_emails 1 do
            post api_app_v1_registration_path, params: { email: " Pilot@Example.com ", first_name: "Ada", last_name: "Lindqvist" }, as: :json
          end
          User.find_by!(email_address: "pilot@example.com")
        end

        def delivered_code(user)
          mail = UserMailer.email_verification(user).deliver_now
          assert_equal [ user.email_address ], mail.to
          assert_includes mail.body.decoded, new_email_verification_path
          mail.body.decoded.match(/code is ([0-9]{6})\./)[1]
        end

        def verify(user, code, password: PASSWORD)
          post verify_api_app_v1_registration_path, params: { email: user.email_address, otp_code: code, password: password, device_name: "Test" }, as: :json
        end

        def sign_up
          user = request_registration
          verify(user, delivered_code(user))
          assert_response :created
          @token = response.parsed_body.fetch("token")
          user.reload
        end

        def bearer(token)
          { "Authorization" => "Bearer #{token}" }
        end
      end
    end
  end
end
