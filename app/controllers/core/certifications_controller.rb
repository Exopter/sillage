module Core
  class CertificationsController < BaseController
    before_action :set_user

    def index
      @history = @user.user_certifications.includes(granted_by: :avatar_attachment, revoked_by: :avatar_attachment).order(created_at: :desc, id: :desc).to_a
      @active = @history.reject(&:revoked_at).index_by(&:code)
    end

    def create
      code = params.require(:code)
      return head :unprocessable_entity unless UserCertification::CATALOG.key?(code)

      @user.with_lock do
        @user.user_certifications.active.find_or_create_by!(code:) { |grant| grant.granted_by = Current.user }
      end
      redirect_to core_user_certifications_path(@user), status: :see_other, notice: "Certification granted."
    end

    def destroy
      @user.user_certifications.find(params[:id]).revoke!(Current.user)
      redirect_to core_user_certifications_path(@user), status: :see_other, notice: "Certification revoked."
    end

    private

    def set_user
      @user = User.account_directory.find(params[:user_id])
    end
  end
end
