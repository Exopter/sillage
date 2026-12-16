class FlightCommentsController < ApplicationController
  before_action :set_flight
  before_action :set_owned_comment, only: [ :edit, :update, :destroy ]
  before_action :disable_caching

  def index
    render_comments
  end

  def create
    @new_comment = @flight.comments.build(comment_params.merge(user: Current.user))
    assign_images(@new_comment)
    if @new_comment.save
      redirect_to flight_comments_path(@flight, result: "created"), status: :see_other
    else
      render_comments(status: :unprocessable_entity)
    end
  end

  def edit
    @editing_comment = @comment
    render_comments
  end

  def update
    saved = @comment.with_lock do
      @comment.assign_attributes(comment_params)
      assign_images(@comment)
      @comment.save && update_checklist
    end
    if saved
      redirect_to flight_comments_path(@flight, result: "updated"), status: :see_other
    else
      @editing_comment = @comment
      render_comments(status: :unprocessable_entity)
    end
  end

  def destroy
    @comment.destroy!
    redirect_to flight_comments_path(@flight, result: "deleted"), status: :see_other
  end

  private

  def disable_caching
    response.headers["Cache-Control"] = "no-store"
  end

  def set_flight
    scope = action_name == "index" ? Flight.visible_to(Current.user) : Flight.editable_by(Current.user)
    @flight = scope.find(params[:flight_id])
  end

  def set_owned_comment
    @comment = @flight.comments.where(user: Current.user).find(params[:id])
  end

  def comment_params
    params.require(:flight_comment).permit(:body)
  end

  # The debrief checklist is corrected in the same form as its entry.
  def update_checklist
    debrief = @comment.flight_debrief
    values = params[:checklist]&.permit(*DebriefChecklist::KEYS)&.to_h
    return true unless debrief && values

    debrief.with_lock { debrief.update!(checklist: DebriefChecklist.edit(debrief.checklist, values)) }
    true
  end

  def assign_images(comment)
    attributes = params.require(:flight_comment).permit(images: [], remove_image_ids: [])
    comment.assign_images(uploads: attributes[:images], removal_ids: attributes[:remove_image_ids])
  end

  def render_comments(status: :ok)
    render partial: "flight_comments/comments", locals: {
      refresh_analysis: turbo_frame_request? && action_name == "index",
      flight: @flight, new_comment: @new_comment, editing_comment: @editing_comment,
      message: { "created" => "Comment posted.", "updated" => "Comment updated.", "deleted" => "Comment deleted." }[params[:result]]
    }, status:
  end
end
