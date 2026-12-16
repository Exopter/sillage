class FlightDebriefsController < ApplicationController
  rate_limit to: 10, within: 1.minute, only: :realtime
  rate_limit to: 40, within: 1.minute, only: :checklist
  rate_limit to: 40, within: 1.minute, only: :live
  before_action :set_flight
  before_action :set_debrief, except: :create

  def create
    # A requested stop is enough: the recording may begin while the ground station finishes saving.
    if @flight.live? && @flight.signal_sessions.where(status: %w[live syncing], stop_requested_at: nil).exists?
      return render json: { error: "End the live session before recording a debrief." }, status: :conflict
    end
    uuid = params.require(:uuid).to_s
    return head :unprocessable_entity unless uuid.match?(/\A[0-9a-f-]{36}\z/)
    @flight.with_lock do
      @debrief = @flight.flight_debriefs.find_by(uuid:)
      unless @debrief
        # A reservation opened ahead of a recording that never came must not block the next one. The
        # operator's own unused reservation gives way at once: the phone records first and reserves
        # in the background, so a refusal here would strand audio already captured on it. A
        # reservation that holds audio or live words is a debrief, never a leftover.
        open = @flight.flight_debriefs.where(status: "recording")
        open.where(updated_at: ...30.minutes.ago).or(open.where(user: Current.user)).find_each { |stale| stale.destroy! if stale.unused? }
        if open.where.not(user: Current.user).exists?
          return render json: { error: "A debrief is already recording on another device." }, status: :conflict
        end
        @debrief = @flight.flight_debriefs.create!(uuid:, user: Current.user)
      end
    end
    raise ActiveRecord::RecordNotFound unless @debrief.user_id == Current.user.id
    render json: payload
  end

  def destroy
    @debrief.with_lock do
      return head :conflict if @debrief.status.in?(%w[processing published])
      @debrief.destroy!
    end
    head :no_content
  end

  def show
    render json: payload
  end

  def upload
    file = params.require(:audio)
    unless file.is_a?(ActionDispatch::Http::UploadedFile) && file.size.between?(1, 100.megabytes) && %w[audio/webm audio/mp4 audio/ogg video/webm video/mp4].include?(Marcel::MimeType.for(file.tempfile))
      return render json: { error: "Upload a supported audio recording up to 100 MB." }, status: :unprocessable_entity
    end
    @debrief.with_lock do
      unless @debrief.audio.attached?
        file.tempfile.rewind
        @debrief.audio.attach(file)
        @debrief.update!(status: "uploaded")
      end
      @debrief.publish_entry!(Current.user)
    end
    render json: payload
  end

  def update
    @debrief.with_lock do
      return head :conflict unless @debrief.status == "ready"
      @debrief.update!(summary: params.require(:summary))
    end
    render json: payload
  end

  def process_audio
    @debrief.with_lock do
      return head :conflict unless @debrief.audio.attached?
      if @debrief.status.in?(%w[uploaded failed]) || (@debrief.status == "processing" && @debrief.updated_at < 10.minutes.ago)
        @debrief.update!(status: "uploaded", transcript: params[:transcript].to_s.first(200_000).presence || @debrief.transcript)
        FlightDebriefJob.perform_later(@debrief.id)
      end
      checklist = DebriefChecklist.sanitize(params[:checklist]&.to_unsafe_h)
      @debrief.update!(checklist: @debrief.checklist.merge(checklist)) if checklist.any?
      # Drafts recorded before automatic publication reach the Pilot log here.
      @debrief.publish_entry!(Current.user)
      @debrief.update!(status: "published") if @debrief.status == "ready"
    end
    replace_previous if params[:replaces].present?
    render json: payload
  end

  def realtime
    return head :conflict unless @debrief.status == "recording"
    render json: Debriefs::OpenAi.new.realtime
  rescue Debriefs::OpenAi::Error => error
    render json: { error: error.message }, status: :service_unavailable
  end

  # What the phone has heard so far, kept while the pilot talks: if the audio never arrives
  # (FLT-2026-100, 17 November 2026), the debrief still exists with its words and its checklist.
  def live
    return head :conflict unless @debrief.status == "recording"
    transcript = params[:transcript].to_s.first(200_000).presence
    checklist = DebriefChecklist.sanitize(params[:checklist]&.to_unsafe_h)
    @debrief.update!(transcript: transcript || @debrief.transcript, checklist: @debrief.checklist.merge(checklist), updated_at: Time.current)
    head :no_content
  end

  # Live reading of the checklist while the pilot is still talking.
  def checklist
    return head :conflict unless @debrief.status == "recording"
    transcript = params[:transcript].to_s
    return render json: { checklist: {} } if transcript.strip.length < 8

    # Live reading favours speed; the final pass over the whole recording reasons more.
    render json: { checklist: Debriefs::OpenAi.new.checklist(transcript, effort: "none") }
  rescue Debriefs::OpenAi::Error => error
    render json: { error: error.message }, status: :service_unavailable
  end

  def publish
    @debrief.with_lock do
      unless @debrief.flight_comment
        return head :conflict unless @debrief.status == "ready"
        comment = @flight.comments.create!(user: Current.user, body: params[:summary].presence || @debrief.summary)
        @debrief.update!(flight_comment: comment, status: "published", summary: comment.body)
      end
    end
    render json: payload
  end

  private

  def set_flight
    no_store
    @flight = Flight.editable_by(Current.user).find(params[:flight_id])
  end

  def set_debrief
    @debrief = @flight.flight_debriefs.find(params[:id])
    raise ActiveRecord::RecordNotFound unless @debrief.user_id == Current.user.id || (action_name == "show" && @debrief.status == "published")
  end

  # A debrief recorded again takes the place of the one it was started from.
  def replace_previous
    previous = @flight.flight_debriefs.where(user: Current.user).where.not(id: @debrief.id).find_by(id: params[:replaces])
    return unless previous

    comment = previous.flight_comment
    previous.destroy!
    comment&.destroy!
  end

  def payload
    @debrief.as_json(only: %i[id uuid status transcript summary error_message]).merge(
      url: flight_debrief_path(@flight, @debrief), published: @debrief.flight_comment_id.present?, audio: @debrief.audio.attached?)
  end
end
