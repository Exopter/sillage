module Api
  module App
    module V1
      # Test flight operations prepared in Sillage and run from the phone.
      class FlightOperationsController < BaseController
        before_action :require_operations_access
        before_action :set_operation, only: %i[show update]

        def index
          operations = FlightOperation.open.ordered
          render json: { operations: operations.map { |operation| summary(operation) } }
        end

        # 204 when the phone already has this revision.
        def show
          return head :no_content if params[:after].present? && params[:after].to_i == @operation.revision

          render json: payload
        end

        def update
          return render_error(:unprocessable_entity, "operation_closed", "This operation is closed in Sillage.") if @operation.closed?

          log = params.require(:log).to_unsafe_h
          FlightOperations::Log.new(@operation, viewer: current_user).write!(log, base_revision: params.require(:base_revision).to_i)
          render json: payload
        rescue FlightOperations::Log::Conflict
          render json: payload, status: :conflict
        rescue FlightOperations::Log::Invalid => error
          Rails.logger.warn("Flight operation #{@operation.id} refused a log: #{error.message}")
          render_error :unprocessable_entity, "invalid_log", "Sillage could not read this flight log."
        end

        private

        def require_operations_access
          render_error :forbidden, "forbidden", "Flight operations need an Operations or Administrator account." unless current_user.operations_access?
        end

        def set_operation
          @operation = FlightOperation.find_by(id: params[:id])
          render_error :not_found, "not_found", "This operation is no longer in Sillage." unless @operation
        end

        def payload
          summary(@operation.reload).merge(log: FlightOperations::Log.new(@operation, viewer: current_user).as_json)
        end

        def summary(operation)
          { id: operation.id, name: operation.name, starts_on: operation.starts_on.iso8601, ends_on: operation.ends_on.iso8601,
            closed: operation.closed?, revision: operation.revision }
        end
      end
    end
  end
end
