module Api
  module App
    module V1
      # The phone of this sign-in, for notifications.
      class PushDevicesController < BaseController
        rescue_from ActiveRecord::RecordInvalid do
          render_error :unprocessable_entity, "invalid", "Invalid push token."
        end

        def update
          PushDevice.register!(app_token: current_app_token, token: params.require(:token).to_s, platform: params.require(:platform).to_s)
          head :no_content
        end
      end
    end
  end
end
