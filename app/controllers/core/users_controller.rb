module Core
  class UsersController < BaseController
    before_action :set_user, only: %i[edit update destroy resend_invitation disable enable reset_two_factor]

    def index
      @users = User.account_directory.includes(:active_certifications, :avatar_attachment).order(:first_name, :last_name, :email_address)
    end

    def new
      @user = User.new(role: "user")
    end

    def create
      @user = User.invite!(email_address: requested_email_address, role: requested_role, **requested_profile)
      redirect_to core_users_path, notice: "Invitation sent to #{@user.email_address}."
    rescue ActiveRecord::RecordInvalid => error
      @user = error.record
      flash.now[:alert] = @user.errors.full_messages.to_sentence
      render :new, status: :unprocessable_entity
    end

    def edit
    end

    def update
      if demoting_last_active_admin?
        redirect_to edit_core_user_path(@user), alert: "At least one active admin is required."
      elsif save_account
        redirect_to core_users_path, notice: "User updated."
      else
        flash.now[:alert] = @user.errors.full_messages.to_sentence
        render :edit, status: :unprocessable_entity
      end
    end

    def destroy
      if @user == Current.user
        return redirect_to edit_core_user_path(@user), status: :see_other, alert: "You cannot delete your own account."
      end

      deleted = User.transaction do
        accounts = User.account_directory.where(id: [ Current.user.id, @user.id ]).order(:id).lock.index_by(&:id)
        actor = accounts[Current.user.id]
        user = accounts.fetch(@user.id) { raise ActiveRecord::RecordNotFound }
        next false unless actor&.admin? && !actor.disabled?

        Accounts::Deletion.new(user).call
        true
      end

      if deleted
        redirect_to core_users_path, status: :see_other, notice: "User deleted."
      else
        redirect_to core_users_path, status: :see_other, alert: "Admin access is required."
      end
    rescue ActiveJob::EnqueueError, ActiveRecord::RecordNotDestroyed, ActiveRecord::InvalidForeignKey
      redirect_to edit_core_user_path(@user), status: :see_other, alert: "The user could not be deleted. Try again."
    end

    def resend_invitation
      if @user.invitation_pending?
        @user.send_invitation!
        redirect_to core_users_path, notice: "Invitation resent to #{@user.email_address}."
      else
        redirect_to core_users_path, alert: "This user has already accepted their invitation."
      end
    end

    def disable
      if @user == Current.user
        redirect_to core_users_path, alert: "You cannot disable your own account."
      elsif last_active_admin?(@user)
        redirect_to core_users_path, alert: "At least one active admin is required."
      else
        @user.update!(disabled_at: Time.current)
        @user.sessions.destroy_all
        redirect_to core_users_path, notice: "User disabled."
      end
    end

    def enable
      @user.update!(disabled_at: nil)
      redirect_to core_users_path, notice: "User enabled."
    end

    def reset_two_factor
      @user.reset_totp!
      redirect_to core_users_path, notice: "Two-factor authentication reset."
    end

    private

    def set_user
      @user = User.account_directory.find(params[:id])
    end

    def save_account
      if params[:user].key?(:certification_codes)
        codes = params[:user][:certification_codes]
        raise ActionController::BadRequest unless codes.is_a?(Array) && (codes - UserCertification::CATALOG.keys - [ "" ]).empty?

        @selected_codes = codes.compact_blank.uniq
      end

      @user.with_lock do
        @user.assign_attributes(params.require(:user).permit(:email_address))
        if @user.email_address_changed?
          @user.email_code_issued_at = nil
          @user.email_code_failures = 0
        end
        @user.update!(role: requested_role, **requested_profile)
        if @selected_codes
          active = @user.active_certifications.index_by(&:code)
          (active.keys - @selected_codes).each { |code| active.fetch(code).revoke!(Current.user) }
          (@selected_codes - active.keys).each { |code| @user.user_certifications.create!(code:, granted_by: Current.user) }
        end
      end
      true
    rescue ActiveRecord::RecordInvalid => error
      @user.errors.add(:base, error.message) unless error.record == @user
      false
    rescue ActiveRecord::RecordNotUnique => error
      raise unless error.cause.respond_to?(:result) &&
        error.cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "index_users_on_email_address"

      @user.errors.add(:email_address, :taken)
      false
    end

    def requested_email_address
      params.require(:user).require(:email_address)
    end

    def requested_role
      params.require(:user).require(:role)
    end

    def requested_profile
      params.require(:user).permit(:first_name, :last_name, :membership_tier, *User::WING_SETTINGS).to_h.symbolize_keys
    end

    def demoting_last_active_admin?
      @user.admin? && requested_role != "admin" && last_active_admin?(@user)
    end

    def last_active_admin?(user)
      user.admin? && !user.disabled? && User.active.admins.where.not(id: user.id).none?
    end
  end
end
