module Api
  module App
    module V1
      class FieldCampaignsController < BaseController
        before_action :set_campaign, except: :index
        skip_after_action :prevent_response_caching, only: :avatar

        rescue_from FlightOperations::FieldCampaign::Forbidden, ActiveRecord::RecordNotFound do
          render_error :forbidden, "forbidden", "Campaign unavailable. Check your crew or team assignment."
        end

        rescue_from FlightOperations::FieldCampaign::Conflict, ActiveRecord::RecordNotUnique do
          render_error :conflict, "conflict", "Campaign or checklist changed. Review the current data."
        end

        rescue_from ActiveRecord::RecordInvalid, ArgumentError do
          render_error :unprocessable_entity, "invalid", "Check the submitted values."
        end

        def index
          records = FlightOperation.open.where(id: FlightOperationCrewMember.where(user: current_user).select(:flight_operation_id))
            .or(FlightOperation.open.followed_by(current_user)).ordered
          render json: { campaigns: records.filter_map do |operation|
            campaign = FlightOperations::FieldCampaign.new(operation, current_user)
            campaign.summary if campaign.readable?
          end }
        end

        def show
          render json: @campaign.snapshot
        end

        def update
          if params[:kind] == "debrief" && params[:submissionId].present?
            return render json: @campaign.submit_debrief!(params)
          end

          @campaign.apply!(params)
          set_campaign
          show
        end

        def display_pass
          pass = @campaign.display_pass
          return render_error(:not_found, "no_display", "No linked Display on this aircraft.") unless pass

          render json: pass
        end

        # A new photo is a new attachment: the phone can keep this one, and show it offline.
        def avatar
          expires_in 1.month
          send_avatar @campaign.avatar(params[:avatar_id])
        end

        private

        def set_campaign
          @campaign = FlightOperations::FieldCampaign.new(FlightOperation.open.find(params[:id]), current_user)
        end
      end
    end
  end
end
