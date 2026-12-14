class SignalSessionsController < ApplicationController
  def retry_processing
    session = SignalSession.accessible_to(Current.user).find_by!(uuid: params[:id])
    unless session.status == "completed" && session.flight && session.materialization_status != "complete"
      redirect_to signal_path(view: "home"), alert: "This flight does not need processing."
      return
    end

    Signal::CompleteSession.new(signal_session: session, disposition: "save").call
    redirect_to flight_path(session.flight), notice: "Flight processing resumed. Your recording is saved."
  end

  def create
    redirect_to signal_path, alert: "Flight control is in Ops.", status: :see_other
  end
end
