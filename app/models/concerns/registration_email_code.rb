module RegistrationEmailCode
  VALIDITY = 10.minutes
  MAX_ATTEMPTS = 5
  INVALID_CODE_MESSAGE = "Check the six-digit code in your email. Codes expire after 10 minutes. After five incorrect attempts, wait 10 minutes and request another code."

  # Mail jobs derive the code at delivery so it never appears in job arguments.
  def registration_code_for_delivery
    with_lock do
      next unless awaiting_email_verification?

      unless current_email_code?
        update!(email_code_issued_at: Time.current.change(usec: 0), email_code_failures: 0)
      end
      derived_email_code if email_code_failures < MAX_ATTEMPTS
    end
  end

  def verify_registration_code(code:, password:)
    with_lock do
      next :invalid_code unless awaiting_email_verification? && current_email_code? && email_code_failures < MAX_ATTEMPTS

      unless code.match?(/\A[0-9]{6}\z/) && ActiveSupport::SecurityUtils.secure_compare(derived_email_code, code)
        increment!(:email_code_failures)
        next :invalid_code
      end

      next :invalid_password unless password.length >= 8 && password.bytesize <= 72 && !password.include?("\0")

      update!(password: password, invitation_accepted_at: Time.current, email_code_issued_at: nil, email_code_failures: 0)
      yield if block_given?
      :verified
    end
  end

  private

  def current_email_code?
    email_code_issued_at.present? && email_code_issued_at > VALIDITY.ago
  end

  def derived_email_code
    key = Rails.application.key_generator.generate_key("public signup email code", 32)
    input = [ id, email_address, email_code_issued_at.to_i ].to_json
    number = OpenSSL::HMAC.digest("SHA256", key, input).unpack1("Q>")
    format("%06d", number % 1_000_000)
  end
end
