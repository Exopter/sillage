class EmailVerificationsController < ApplicationController
  layout "authentication"
  allow_unauthenticated_access
  skip_before_action :present_membership_welcome
  rate_limit only: :create, to: 20, within: 10.minutes

  def new
  end

  def create
    user = User.find_by(email_address: params[:email].to_s)
    case user&.verify_registration_code(code: params[:otp_code].to_s, password: params[:password].to_s)
    when :verified
      redirect_to new_session_path, notice: "Email verified. You can now sign in to the Exopter app or here."
    when :invalid_password
      flash.now[:alert] = "Choose a password with at least 8 characters and at most 72 bytes."
      render :new, status: :unprocessable_entity
    else
      flash.now[:alert] = RegistrationEmailCode::INVALID_CODE_MESSAGE
      render :new, status: :unprocessable_entity
    end
  end
end
