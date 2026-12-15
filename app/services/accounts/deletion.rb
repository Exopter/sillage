module Accounts
  # Removes owned flight data and credentials. Where retained operational records
  # still reference the user, a disabled anonymous row preserves those references.
  class Deletion
    def initialize(user)
      @user = user
      @blob_ids = []
    end

    def call
      User.transaction do
        @user.lock!
        delete_recordings
        delete_flights
        delete_owned_content
        release_recorders
        DeviceActivity.where(actor: @user).update_all(actor_id: nil)
        delete_credentials

        if retained_references?
          anonymize
        else
          @user.destroy!
        end
        queue_file_purge
      end
    end

    private

    # Uploads first: they reference the imports and recorder ownerships removed below.
    def delete_recordings
      @user.lite_recording_uploads.find_each do |upload|
        detach_files(upload)
        upload.delete
      end
    end

    def delete_flights
      @user.flight_imports.find_each { |import| Flights::DeleteRecording.new(flight_import: import).call }
      @user.flights.reload.find_each { |flight| Flights::DeleteRecording.new(flight:).call }
    end

    def delete_owned_content
      @user.flight_comments.find_each do |comment|
        detach_files(comment)
        comment.destroy!
      end
      @user.feedbacks.find_each do |feedback|
        detach_files(feedback)
        feedback.destroy!
      end
      @user.flight_folders.destroy_all
      FlightFolderMembership.where(user: @user).delete_all
    end

    def release_recorders
      RecorderClaim.where(user: @user).delete_all
      @user.recorder_ownerships.active.find_each(&:unlink!)
      RecorderOwnership.where(user: @user).delete_all
    end

    def delete_credentials
      AppToken.where(user: @user).delete_all
      Session.where(user: @user).delete_all
      detach_files(@user)
    end

    def retained_references?
      @user.piloted_flights.exists? ||
        @user.signal_sessions.exists? ||
        @user.created_wifi_credentials.exists? ||
        UserCertification.where(user: @user).or(UserCertification.where(granted_by: @user)).or(UserCertification.where(revoked_by: @user)).exists? ||
        FirmwarePublication.exists?(publisher: @user) ||
        FdrImportCommand.exists?(requested_by: @user) ||
        FdrRecordingCommand.exists?(requested_by: @user) ||
        [ FdrRecording, FlightDebrief, ImuCheck, RecorderConnection, SignalStation ].any? { |model| model.exists?(user: @user) }
    end

    def anonymize
      @user.update_columns(
        email_address: "deleted-#{@user.id}@#{User::DELETED_EMAIL_DOMAIN}",
        first_name: nil, last_name: nil, password_digest: nil,
        invitation_sent_at: nil, invitation_accepted_at: nil, email_code_issued_at: nil, email_code_failures: 0,
        membership_tier: nil, member_number: nil, membership_started_at: nil, membership_welcomed_at: nil,
        wing_settings_updated_at: nil, **User::WING_SETTINGS.index_with(nil),
        otp_secret_ciphertext: nil, otp_enabled_at: nil, otp_last_verified_at: nil,
        disabled_at: Time.current, updated_at: Time.current
      )
    end

    def detach_files(record)
      attachments = ActiveStorage::Attachment.where(record:)
      @blob_ids.concat(attachments.pluck(:blob_id))
      attachments.delete_all
    end

    def queue_file_purge
      return if @blob_ids.empty?

      raise ActiveJob::EnqueueError, "File cleanup could not be queued." unless PurgeFlightDataJob.perform_later(@blob_ids.uniq)
    end
  end
end
