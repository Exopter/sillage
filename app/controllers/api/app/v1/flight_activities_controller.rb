module Api
  module App
    module V1
      class FlightActivitiesController < BaseController
        def update
          token = params.require(:token).to_s
          return head :unprocessable_entity unless token.match?(/\A(?:[a-f0-9]{2}){16,256}\z/)

          if params[:activity_id].present?
            activity = FlightActivity.find_by(id: params[:activity_id], app_token: current_app_token)
            return head :not_found unless activity

            if activity.update_token != token
              activity.update!(update_token: token)
              FlightActivitiesJob.perform_later(activity.flight_id)
            end
          else
            AppToken.transaction do
              previous = AppToken.where(activity_token: token).where.not(id: current_app_token.id)
              FlightActivity.where(app_token: previous).delete_all
              previous.update_all(activity_token: nil)
              current_app_token.update!(activity_token: token, activity_sandbox: params[:sandbox] == true)
            end
          end
          head :no_content
        end
      end
    end
  end
end
