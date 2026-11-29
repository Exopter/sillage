module Api
  module App
    module V1
      class RegistrationsController < BaseController
        skip_before_action :authenticate_app_token
        rate_limit only: :create, to: 5, within: 10.minutes, name: "ip", by: -> { request.remote_ip }, with: -> { render_rate_limited }
        rate_limit only: :create, to: 3, within: 10.minutes, name: "email", by: -> { Digest::SHA256.hexdigest(registration_email) }, with: -> { render_rate_limited }

        rate_limit only: :verify, to: 20, within: 10.minutes, name: "verify", with: -> { render_rate_limited }

        def create
          user = User.find_or_initialize_by(email_address: registration_email)
          if user.new_record?
            user.assign_attributes(first_name: params[:first_name], last_name: params[:last_name], role: "user")
            user.validate
            user.errors.add(:first_name, :blank) if user.first_name.blank?
            user.errors.add(:last_name, :blank) if user.last_name.blank?
            if user.errors.any?
              return render_error :unprocessable_entity, "invalid_account", user.errors.full_messages.to_sentence,
                fields: user.errors.attribute_names.map(&:to_s).uniq
            end

            user.save!
          end

          UserMailer.email_verification(user).deliver_later if user.awaiting_email_verification?
          verification_response
        rescue ActiveRecord::RecordNotUnique
          verification_response
        rescue ActiveRecord::RecordInvalid => error
          raise unless error.record.errors.of_kind?(:email_address, :taken)

          verification_response
        end

        def verify
          user = User.find_by(email_address: registration_email)
          token = nil
          result = user&.verify_registration_code(code: params[:otp_code].to_s, password: params[:password].to_s) do
            token = AppToken.issue!(user:, device_name: params[:device_name])
          end
          case result
          when :verified
            render json: { token: token.token, account: account_payload(user) }, status: :created
          when :invalid_password
            render_error :unprocessable_entity, "invalid_account", "Choose a password with at least 8 characters and at most 72 bytes.", fields: [ "password" ]
          else
            render_error :unprocessable_entity, "invalid_email_code", RegistrationEmailCode::INVALID_CODE_MESSAGE
          end
        end

        private

        def registration_email
          params.require(:email).to_s.strip.downcase
        end

        def verification_response
          message = "Check your email for a verification code and instructions. If you already have an account, sign in."
          # Earlier app releases only display registration instructions through their field-error response.
          return render_error :unprocessable_entity, "invalid_account", message, fields: [] if params.key?(:password)

          render json: { verification_required: true, verification_method: "code", message: }, status: :accepted
        end

        def render_rate_limited
          render_error :too_many_requests, "rate_limited", "Too many sign-up requests. Try again in a few minutes."
        end
      end
    end
  end
end
