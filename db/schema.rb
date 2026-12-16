# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_16_190000) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  create_table "active_storage_attachments", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "record_id", null: false
    t.string "record_type", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.string "content_type"
    t.datetime "created_at", null: false
    t.string "filename", null: false
    t.string "key", null: false
    t.text "metadata"
    t.string "service_name", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "aircraft", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.text "notes"
    t.string "registration", null: false
    t.datetime "updated_at", null: false
    t.string "aircraft_type", default: "Other", null: false
    t.integer "wing_number"
    t.index ["registration"], name: "index_aircraft_on_registration", unique: true
    t.index ["wing_number"], name: "index_aircraft_on_wing_number", unique: true
  end

  create_table "app_tokens", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "token_digest", null: false
    t.string "device_name"
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "activity_token"
    t.boolean "activity_sandbox", default: false, null: false
    t.index ["activity_token"], name: "index_app_tokens_on_activity_token", unique: true
    t.index ["token_digest"], name: "index_app_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_app_tokens_on_user_id"
  end

  create_table "assemblies", force: :cascade do |t|
    t.string "assembly_method"
    t.datetime "created_at", null: false
    t.string "fdr_component_type"
    t.bigint "fdr_functional_configuration_id"
    t.jsonb "imu_mount_history", default: [], null: false
    t.string "imu_mount_profile", default: "sensor_native", null: false
    t.string "internal_number"
    t.jsonb "legacy_identity", default: {}, null: false
    t.string "name", null: false
    t.text "notes"
    t.bigint "parent_id"
    t.string "serial_number"
    t.string "serviceability_state", default: "in_preparation", null: false
    t.datetime "updated_at", null: false
    t.jsonb "imu_zero_history", default: [], null: false
    t.index "lower((serial_number)::text)", name: "index_assemblies_on_lower_serial_number", unique: true, where: "((serial_number IS NOT NULL) AND ((serial_number)::text <> ''::text))"
    t.index ["fdr_functional_configuration_id"], name: "index_assemblies_on_fdr_functional_configuration_id"
    t.index ["internal_number"], name: "index_assemblies_on_internal_number", unique: true
    t.index ["parent_id"], name: "index_assemblies_on_parent_id"
    t.check_constraint "COALESCE(fdr_functional_configuration_id IS NULL AND fdr_component_type IS NULL AND assembly_method IS NULL OR fdr_functional_configuration_id IS NOT NULL AND serial_number IS NOT NULL AND name::text = serial_number::text AND (fdr_component_type IS NULL AND (assembly_method::text = ANY (ARRAY['PERF'::character varying, 'PCB'::character varying]::text[])) OR fdr_component_type::text = 'SYSTEMS'::text AND assembly_method IS NULL OR (fdr_component_type::text = ANY (ARRAY['SEAT'::character varying, 'CENTRAL'::character varying, 'AIRSPEED'::character varying, 'DISPLAY'::character varying, 'PACK'::character varying, 'LITE'::character varying]::text[])) AND assembly_method::text = 'PCB'::text), false)", name: "assemblies_exofdr_identity"
  end

  create_table "asset_identifiers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "identifiable_id", null: false
    t.string "identifiable_type", null: false
    t.datetime "updated_at", null: false
    t.index ["identifiable_type", "identifiable_id"], name: "index_asset_identifiers_on_identifiable", unique: true
  end

  create_table "checklist_versions", force: :cascade do |t|
    t.jsonb "phases", null: false
    t.bigint "author_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "published_at"
    t.string "version_label"
    t.string "base_label"
    t.integer "lock_version", default: 0, null: false
    t.index "(1)", name: "one_checklist_draft", unique: true, where: "(published_at IS NULL)"
    t.index ["author_id"], name: "index_checklist_versions_on_author_id"
    t.index ["version_label"], name: "index_checklist_versions_on_version_label", unique: true
    t.check_constraint "(published_at IS NULL) = (version_label IS NULL)", name: "checklist_publication_label"
  end

  create_table "device_activities", force: :cascade do |t|
    t.bigint "actor_id"
    t.datetime "created_at", null: false
    t.json "details", default: {}, null: false
    t.bigint "embedded_controller_id", null: false
    t.string "event_type", null: false
    t.datetime "occurred_at", null: false
    t.string "source", null: false
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_device_activities_on_actor_id"
    t.index ["embedded_controller_id", "occurred_at"], name: "idx_on_embedded_controller_id_occurred_at_393a0b301f"
    t.index ["embedded_controller_id"], name: "index_device_activities_on_embedded_controller_id"
    t.index ["event_type"], name: "index_device_activities_on_event_type"
  end

  create_table "embedded_controllers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "device_id"
    t.string "device_model"
    t.text "fdr_auth_key_ciphertext"
    t.datetime "fdr_auth_key_installed_at"
    t.datetime "last_identified_at"
    t.string "last_seen_firmware"
    t.integer "mavlink_component_id"
    t.integer "mavlink_system_id"
    t.bigint "part_id"
    t.datetime "updated_at", null: false
    t.jsonb "firmware_update", default: {}, null: false
    t.bigint "display_pass_generation", default: 1, null: false
    t.jsonb "display_pass_holders", default: [], null: false
    t.index ["device_id"], name: "index_embedded_controllers_on_device_id", unique: true, where: "((device_id IS NOT NULL) AND ((device_id)::text <> ''::text))"
    t.index ["part_id"], name: "index_embedded_controllers_on_part_id", unique: true
  end

  create_table "fdr_board_installations", force: :cascade do |t|
    t.bigint "assembly_id", null: false
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.datetime "installed_at", null: false
    t.datetime "removed_at"
    t.datetime "updated_at", null: false
    t.string "confirmed_name"
    t.index ["assembly_id"], name: "index_fdr_board_installations_on_assembly_id"
    t.index ["assembly_id"], name: "one_active_board_per_fdr", unique: true, where: "(removed_at IS NULL)"
    t.index ["embedded_controller_id"], name: "index_fdr_board_installations_on_embedded_controller_id"
    t.index ["embedded_controller_id"], name: "one_active_fdr_per_board", unique: true, where: "(removed_at IS NULL)"
    t.check_constraint "removed_at IS NULL OR removed_at > installed_at", name: "fdr_board_installation_dates"
  end

  create_table "fdr_functional_configurations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "planned_capabilities", null: false
    t.datetime "updated_at", null: false
    t.integer "version", null: false
    t.index ["version"], name: "index_fdr_functional_configurations_on_version", unique: true
    t.check_constraint "version >= 0", name: "fdr_configuration_version_nonnegative"
  end

  create_table "fdr_import_commands", force: :cascade do |t|
    t.datetime "acknowledged_at"
    t.integer "action", null: false
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.datetime "expires_at", null: false
    t.bigint "file_boot_id", default: 0, null: false
    t.integer "file_index", default: 0, null: false
    t.bigint "recorder_boot_id", null: false
    t.bigint "requested_by_id", null: false
    t.integer "result"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id"], name: "index_fdr_import_commands_on_embedded_controller_id"
    t.index ["requested_by_id"], name: "index_fdr_import_commands_on_requested_by_id"
  end

  create_table "fdr_recording_commands", force: :cascade do |t|
    t.datetime "acknowledged_at"
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.bigint "requested_by_id", null: false
    t.boolean "requested_enabled", null: false
    t.integer "result"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id", "status"], name: "idx_on_embedded_controller_id_status_4ea14c7edc"
    t.index ["embedded_controller_id"], name: "index_fdr_recording_commands_on_embedded_controller_id"
    t.index ["requested_by_id"], name: "index_fdr_recording_commands_on_requested_by_id"
  end

  create_table "fdr_recordings", force: :cascade do |t|
    t.bigint "boot_id", null: false
    t.datetime "created_at", null: false
    t.string "recorder_key", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "recorder_key", "boot_id"], name: "index_fdr_recordings_on_user_id_and_recorder_key_and_boot_id", unique: true
  end

  create_table "fdr_system_memberships", force: :cascade do |t|
    t.string "component_type", null: false
    t.datetime "created_at", null: false
    t.datetime "installed_at", null: false
    t.bigint "module_assembly_id", null: false
    t.datetime "removed_at"
    t.bigint "system_assembly_id", null: false
    t.datetime "updated_at", null: false
    t.index ["module_assembly_id"], name: "index_fdr_system_memberships_on_module_assembly_id"
    t.index ["module_assembly_id"], name: "one_active_system_per_fdr_module", unique: true, where: "(removed_at IS NULL)"
    t.index ["system_assembly_id", "component_type"], name: "one_active_fdr_module_per_role", unique: true, where: "((removed_at IS NULL) AND ((component_type)::text <> 'PACK'::text))"
    t.index ["system_assembly_id"], name: "index_fdr_system_memberships_on_system_assembly_id"
    t.check_constraint "component_type::text = ANY (ARRAY['SEAT'::character varying::text, 'CENTRAL'::character varying::text, 'AIRSPEED'::character varying::text, 'DISPLAY'::character varying::text, 'PACK'::character varying::text])", name: "fdr_membership_module_type"
    t.check_constraint "removed_at IS NULL OR removed_at >= installed_at", name: "fdr_membership_period"
    t.check_constraint "system_assembly_id <> module_assembly_id", name: "fdr_membership_not_self"
  end

  create_table "fdr_wifi_profiles", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.boolean "enabled", default: true, null: false
    t.datetime "last_provisioned_at"
    t.string "last_provisioned_device_id"
    t.integer "position", null: false
    t.datetime "updated_at", null: false
    t.bigint "wifi_credential_id", null: false
    t.index ["embedded_controller_id", "position"], name: "index_fdr_wifi_profiles_on_device_and_position", unique: true
    t.index ["embedded_controller_id", "wifi_credential_id"], name: "index_fdr_wifi_profiles_on_device_and_credential", unique: true
    t.index ["embedded_controller_id"], name: "index_fdr_wifi_profiles_on_embedded_controller_id"
    t.index ["wifi_credential_id"], name: "index_fdr_wifi_profiles_on_wifi_credential_id"
  end

  create_table "fdr_wifi_uploads", force: :cascade do |t|
    t.bigint "boot_id", null: false
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.text "error_message"
    t.integer "file_index", null: false
    t.string "filename", null: false
    t.bigint "flight_import_id"
    t.integer "format_version", null: false
    t.boolean "priority", default: false, null: false
    t.integer "received_bytes", default: 0, null: false
    t.string "sha256", null: false
    t.integer "size_bytes", null: false
    t.string "status", default: "receiving", null: false
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id", "boot_id", "file_index"], name: "index_fdr_wifi_uploads_on_recorder_file", unique: true
    t.index ["embedded_controller_id"], name: "index_fdr_wifi_uploads_on_embedded_controller_id"
    t.index ["flight_import_id"], name: "index_fdr_wifi_uploads_on_flight_import_id"
    t.index ["token"], name: "index_fdr_wifi_uploads_on_token", unique: true
  end

  create_table "feedbacks", force: :cascade do |t|
    t.string "category", null: false
    t.datetime "created_at", null: false
    t.text "description", null: false
    t.string "page_path"
    t.string "status", default: "new", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["created_at"], name: "index_feedbacks_on_created_at"
    t.index ["user_id"], name: "index_feedbacks_on_user_id"
  end

  create_table "firmware_publications", force: :cascade do |t|
    t.string "model", null: false
    t.string "revision", null: false
    t.string "version", null: false
    t.jsonb "manifest", null: false
    t.boolean "active", default: false, null: false
    t.bigint "publisher_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["model", "revision"], name: "index_firmware_publications_on_model_and_revision", unique: true, where: "active"
    t.index ["model", "version"], name: "index_firmware_publications_on_model_and_version", unique: true
    t.index ["publisher_id"], name: "index_firmware_publications_on_publisher_id"
  end

  create_table "flight_activities", force: :cascade do |t|
    t.bigint "app_token_id", null: false
    t.bigint "flight_id", null: false
    t.string "update_token"
    t.string "state_digest"
    t.datetime "started_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["app_token_id"], name: "index_flight_activities_on_app_token_id"
    t.index ["flight_id", "app_token_id"], name: "index_flight_activities_on_flight_id_and_app_token_id", unique: true
    t.index ["flight_id"], name: "index_flight_activities_on_flight_id"
  end

  create_table "flight_comments", force: :cascade do |t|
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.datetime "edited_at"
    t.bigint "flight_id", null: false
    t.boolean "imported_from_notes", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["flight_id", "created_at", "id"], name: "index_flight_comments_on_flight_id_and_created_at_and_id"
    t.index ["flight_id"], name: "index_flight_comments_on_flight_id"
    t.index ["flight_id"], name: "index_flight_comments_on_imported_note", unique: true, where: "imported_from_notes"
    t.index ["user_id"], name: "index_flight_comments_on_user_id"
    t.check_constraint "length(body) > 0", name: "flight_comments_body_present"
  end

  create_table "flight_debriefs", force: :cascade do |t|
    t.bigint "flight_id", null: false
    t.bigint "user_id", null: false
    t.bigint "flight_comment_id"
    t.string "uuid", null: false
    t.string "status", default: "recording", null: false
    t.text "transcript"
    t.text "summary"
    t.text "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "checklist", default: {}, null: false
    t.index ["flight_comment_id"], name: "index_flight_debriefs_on_flight_comment_id", unique: true
    t.index ["flight_id"], name: "index_flight_debriefs_on_flight_id"
    t.index ["user_id"], name: "index_flight_debriefs_on_user_id"
    t.index ["uuid"], name: "index_flight_debriefs_on_uuid", unique: true
  end

  create_table "flight_folder_memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "flight_folder_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["flight_folder_id", "user_id"], name: "index_folder_memberships_on_folder_and_user", unique: true
    t.index ["flight_folder_id"], name: "index_flight_folder_memberships_on_flight_folder_id"
    t.index ["user_id"], name: "index_flight_folder_memberships_on_user_id"
  end

  create_table "flight_folders", force: :cascade do |t|
    t.string "color", default: "graphite", null: false
    t.datetime "created_at", null: false
    t.string "name", limit: 100, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.string "visibility", default: "private", null: false
    t.bigint "flight_operation_id"
    t.virtual "campaign_key", type: :bigint, as: "COALESCE(flight_operation_id, (0)::bigint)", stored: true
    t.index "user_id, lower((name)::text)", name: "index_flight_folders_on_owner_and_name", unique: true
    t.index ["flight_operation_id"], name: "index_flight_folders_on_flight_operation_id", unique: true
    t.index ["id", "campaign_key"], name: "index_flight_folders_on_id_and_campaign_key", unique: true
    t.index ["user_id"], name: "index_flight_folders_on_user_id"
    t.index ["visibility"], name: "index_flight_folders_on_visibility"
    t.check_constraint "(user_id IS NULL) = (flight_operation_id IS NOT NULL)", name: "folder_owner"
    t.check_constraint "color::text = ANY (ARRAY['field'::character varying::text, 'sky'::character varying::text, 'aqua'::character varying::text, 'amber'::character varying::text, 'violet'::character varying::text, 'graphite'::character varying::text])", name: "flight_folder_color"
    t.check_constraint "visibility::text = ANY (ARRAY['private'::character varying, 'shared'::character varying, 'public'::character varying]::text[])", name: "flight_folder_visibility"
  end

  create_table "flight_imports", force: :cascade do |t|
    t.string "activity_classification"
    t.jsonb "activity_summary", default: {}, null: false
    t.bigint "aircraft_id"
    t.datetime "created_at", null: false
    t.json "details"
    t.string "device_id"
    t.text "error_message"
    t.string "firmware_version"
    t.string "import_type", default: "flysight", null: false
    t.datetime "included_in_flights_at"
    t.datetime "log_started_at"
    t.string "session_id"
    t.string "source_filename"
    t.string "source_sha256"
    t.string "status", default: "pending", null: false
    t.bigint "target_flight_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["aircraft_id"], name: "index_flight_imports_on_aircraft_id"
    t.index ["log_started_at"], name: "index_flight_imports_on_log_started_at"
    t.index ["session_id"], name: "index_flight_imports_on_session_id"
    t.index ["status"], name: "index_flight_imports_on_status"
    t.index ["target_flight_id"], name: "index_flight_imports_on_target_flight_id"
    t.index ["user_id", "activity_classification"], name: "index_flight_imports_on_user_id_and_activity_classification"
    t.index ["user_id", "source_sha256"], name: "index_flight_imports_on_user_and_source_sha256", unique: true, where: "(source_sha256 IS NOT NULL)"
    t.index ["user_id"], name: "index_flight_imports_on_user_id"
    t.check_constraint "activity_classification::text = ANY (ARRAY['moving'::character varying::text, 'stationary'::character varying::text, 'technical'::character varying::text, 'needs_review'::character varying::text])", name: "flight_imports_activity_classification"
  end

  create_table "flight_notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "flight_operation_id", null: false
    t.string "key", null: false
    t.string "title", null: false
    t.string "body", null: false
    t.string "path"
    t.datetime "expires_at", null: false
    t.datetime "sent_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "event"
    t.datetime "dispatch_at"
    t.index ["dispatch_at"], name: "index_flight_notifications_on_dispatch_at", where: "((dispatch_at IS NOT NULL) AND (sent_at IS NULL))"
    t.index ["flight_operation_id"], name: "index_flight_notifications_on_flight_operation_id"
    t.index ["user_id", "flight_operation_id", "key"], name: "index_flight_notifications_once", unique: true
  end

  create_table "flight_operation_checks", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.string "list", null: false
    t.date "day"
    t.string "item_key", null: false
    t.string "signer_name", null: false
    t.datetime "signed_at", null: false
    t.string "note"
    t.string "skipped_reason"
    t.bigint "recorded_by_id"
    t.datetime "removed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "flight_id"
    t.bigint "checklist_version_id"
    t.index ["checklist_version_id"], name: "index_flight_operation_checks_on_checklist_version_id"
    t.index ["flight_id"], name: "index_flight_operation_checks_on_flight_id"
    t.index ["flight_operation_id", "flight_id", "list", "day", "item_key"], name: "index_operation_checks_in_force", unique: true, where: "(removed_at IS NULL)", nulls_not_distinct: true
    t.index ["recorded_by_id"], name: "index_flight_operation_checks_on_recorded_by_id"
    t.check_constraint "(list::text = 'phase_00'::text) = (day IS NULL)", name: "flight_operation_checks_day"
  end

  create_table "flight_operation_crew_members", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.string "role", null: false
    t.string "name", null: false
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_operation_id", "role"], name: "index_operation_crew_on_unique_roles", unique: true, where: "((role)::text <> ALL ((ARRAY['flightOperator'::character varying, 'pilot'::character varying])::text[]))"
    t.index ["flight_operation_id", "user_id"], name: "index_operation_crew_on_operator", unique: true, where: "((role)::text = 'flightOperator'::text)"
    t.index ["flight_operation_id", "user_id"], name: "index_operation_crew_on_pilot", unique: true, where: "((role)::text = 'pilot'::text)"
    t.index ["user_id"], name: "index_flight_operation_crew_members_on_user_id"
  end

  create_table "flight_operation_followers", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.bigint "user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_operation_id", "user_id"], name: "index_operation_followers_on_operation_and_user", unique: true
    t.index ["user_id"], name: "index_flight_operation_followers_on_user_id"
  end

  create_table "flight_operations", force: :cascade do |t|
    t.string "name", null: false
    t.date "starts_on", null: false
    t.date "ends_on", null: false
    t.string "location", null: false
    t.string "time_zone", default: "Europe/Paris", null: false
    t.bigint "aircraft_id"
    t.string "pilot_seat_setting", default: "", null: false
    t.integer "planned_items", default: [], null: false, array: true
    t.integer "revision", default: 0, null: false
    t.datetime "closed_at"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "checklist_version_id"
    t.string "mothership"
    t.string "place_name"
    t.float "latitude"
    t.float "longitude"
    t.string "environment", default: "sky", null: false
    t.string "reference"
    t.index ["aircraft_id"], name: "index_flight_operations_on_aircraft_id"
    t.index ["checklist_version_id"], name: "index_flight_operations_on_checklist_version_id"
    t.index ["created_by_id"], name: "index_flight_operations_on_created_by_id"
    t.index ["reference"], name: "index_flight_operations_on_reference", unique: true
    t.check_constraint "ends_on >= starts_on", name: "flight_operations_dates"
    t.check_constraint "environment::text = ANY (ARRAY['sky'::character varying::text, 'tunnel'::character varying::text])", name: "campaign_environment"
    t.check_constraint "num_nulls(place_name, latitude, longitude) = ANY (ARRAY[0, 3])", name: "flight_operations_place"
  end

  create_table "flight_procedure_approvals", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.string "document", null: false
    t.string "version", null: false
    t.string "source_edited_on", null: false
    t.string "signer_name", null: false
    t.datetime "approved_at", null: false
    t.bigint "recorded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_operation_id", "document", "version", "source_edited_on", "recorded_by_id"], name: "index_procedure_approvals_on_version_and_pilot", unique: true
    t.index ["recorded_by_id"], name: "index_flight_procedure_approvals_on_recorded_by_id"
  end

  create_table "flight_weathers", force: :cascade do |t|
    t.bigint "flight_id", null: false
    t.jsonb "observation", default: {}, null: false
    t.jsonb "revisions", default: [], null: false
    t.integer "lock_version", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_id"], name: "index_flight_weathers_on_flight_id", unique: true
  end

  create_table "flights", force: :cascade do |t|
    t.bigint "aircraft_id"
    t.float "altitude_loss_m"
    t.float "avg_glide_ratio"
    t.string "code", null: false
    t.json "configuration_snapshot", default: {}, null: false
    t.datetime "created_at", null: false
    t.float "distance_m"
    t.float "duration_seconds"
    t.datetime "ended_at"
    t.datetime "exit_at"
    t.bigint "fdr_id"
    t.bigint "flight_import_id"
    t.time "flown_at"
    t.date "flown_on"
    t.bigint "folder_id"
    t.datetime "landing_at"
    t.string "location"
    t.string "location_source"
    t.float "max_altitude_m"
    t.float "max_horizontal_speed_mps"
    t.float "max_vertical_speed_mps"
    t.float "min_altitude_m"
    t.string "name"
    t.text "notes"
    t.datetime "opening_at"
    t.integer "sample_count", default: 0, null: false
    t.integer "sensor_sample_count", default: 0, null: false
    t.datetime "started_at"
    t.string "status", default: "preparation", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.float "video_duration_seconds"
    t.float "video_exit_offset_seconds"
    t.text "video_processing_error"
    t.string "video_processing_status", default: "empty", null: false
    t.string "visibility", default: "private", null: false
    t.bigint "pilot_id", null: false
    t.datetime "remote_start_requested_at"
    t.string "environment", default: "sky", null: false
    t.decimal "tunnel_glide_ratio", precision: 4, scale: 2
    t.bigint "flight_operation_id"
    t.bigint "checklist_version_id"
    t.integer "campaign_number"
    t.virtual "campaign_key", type: :bigint, as: "COALESCE(flight_operation_id, (0)::bigint)", stored: true
    t.index ["aircraft_id"], name: "index_flights_on_aircraft_id"
    t.index ["checklist_version_id"], name: "index_flights_on_checklist_version_id"
    t.index ["code"], name: "index_flights_on_code", unique: true
    t.index ["environment"], name: "index_flights_on_environment"
    t.index ["exit_at"], name: "index_flights_on_exit_at"
    t.index ["fdr_id"], name: "index_flights_on_fdr_id"
    t.index ["flight_import_id"], name: "index_flights_on_flight_import_id"
    t.index ["flight_operation_id", "campaign_number"], name: "index_flights_on_flight_operation_id_and_campaign_number", unique: true
    t.index ["flight_operation_id"], name: "index_flights_on_flight_operation_id"
    t.index ["flown_on"], name: "index_flights_on_flown_on"
    t.index ["folder_id"], name: "index_flights_on_folder_id"
    t.index ["pilot_id"], name: "index_flights_on_pilot_id"
    t.index ["started_at"], name: "index_flights_on_started_at"
    t.index ["status"], name: "index_flights_on_status"
    t.index ["user_id"], name: "index_flights_on_user_id"
    t.index ["video_processing_status"], name: "index_flights_on_video_processing_status"
    t.index ["visibility"], name: "index_flights_on_team_visibility", where: "((visibility)::text = 'team'::text)"
    t.check_constraint "environment::text = ANY (ARRAY['sky'::character varying, 'tunnel'::character varying]::text[])", name: "flights_environment_check"
    t.check_constraint "flight_operation_id IS NULL AND campaign_number IS NULL OR flight_operation_id IS NOT NULL AND folder_id IS NOT NULL AND campaign_number IS NOT NULL AND campaign_number > 0", name: "campaign_filing"
    t.check_constraint "visibility::text = ANY (ARRAY['private'::character varying::text, 'team'::character varying::text])", name: "flights_visibility_check"
  end

  create_table "functions", force: :cascade do |t|
    t.string "code", null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_functions_on_code", unique: true
  end

  create_table "identifier_sequences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "last_value", default: 0, null: false
    t.string "name", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_identifier_sequences_on_name", unique: true
  end

  create_table "imu_checks", force: :cascade do |t|
    t.bigint "boot_id", null: false
    t.bigint "calibration_id"
    t.string "configuration_digest", null: false
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.jsonb "evidence", default: {}, null: false
    t.string "firmware", null: false
    t.bigint "flight_id"
    t.bigint "imu_epoch", null: false
    t.datetime "invalidated_at"
    t.string "invalidation_reason"
    t.string "kind", null: false
    t.string "outcome", null: false
    t.jsonb "summary", default: {}, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "uuid", null: false
    t.index ["calibration_id"], name: "index_imu_checks_on_calibration_id"
    t.index ["embedded_controller_id"], name: "index_imu_checks_on_embedded_controller_id"
    t.index ["flight_id"], name: "index_imu_checks_on_flight_id"
    t.index ["user_id"], name: "index_imu_checks_on_user_id"
    t.index ["uuid"], name: "index_imu_checks_on_uuid", unique: true
  end

  create_table "installations", force: :cascade do |t|
    t.bigint "aircraft_id", null: false
    t.datetime "created_at", null: false
    t.bigint "installable_id", null: false
    t.string "installable_type", null: false
    t.datetime "installed_at", null: false
    t.text "notes"
    t.datetime "removed_at"
    t.datetime "updated_at", null: false
    t.index ["aircraft_id", "removed_at"], name: "index_installations_on_aircraft_id_and_removed_at"
    t.index ["aircraft_id"], name: "index_installations_on_aircraft_id"
    t.index ["installable_type", "installable_id"], name: "index_active_installation_per_asset", unique: true, where: "(removed_at IS NULL)"
    t.index ["installable_type", "installable_id"], name: "index_installations_on_installable"
  end

  create_table "lite_recording_uploads", force: :cascade do |t|
    t.bigint "embedded_controller_id", null: false
    t.bigint "recorder_ownership_id", null: false
    t.bigint "user_id", null: false
    t.bigint "flight_import_id"
    t.bigint "file_id", null: false
    t.bigint "byte_size", null: false
    t.string "sha256", null: false
    t.string "status", default: "queued", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id", "sha256"], name: "one_upload_per_recorder_digest", unique: true
    t.index ["embedded_controller_id"], name: "index_lite_recording_uploads_on_embedded_controller_id"
    t.index ["flight_import_id"], name: "index_lite_recording_uploads_on_flight_import_id"
    t.index ["recorder_ownership_id"], name: "index_lite_recording_uploads_on_recorder_ownership_id"
    t.index ["user_id"], name: "index_lite_recording_uploads_on_user_id"
  end

  create_table "operator_events", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "event_type", default: "marker", null: false
    t.bigint "flight_id"
    t.string "label"
    t.json "metadata", default: {}, null: false
    t.datetime "occurred_at", null: false
    t.bigint "signal_session_id", null: false
    t.datetime "updated_at", null: false
    t.string "uuid", null: false
    t.index ["flight_id"], name: "index_operator_events_on_flight_id"
    t.index ["signal_session_id"], name: "index_operator_events_on_signal_session_id"
    t.index ["uuid"], name: "index_operator_events_on_uuid", unique: true
  end

  create_table "part_installations", force: :cascade do |t|
    t.bigint "assembly_id", null: false
    t.datetime "created_at", null: false
    t.datetime "installed_at", null: false
    t.boolean "installed_at_estimated", default: false, null: false
    t.text "notes"
    t.bigint "part_id", null: false
    t.datetime "removed_at"
    t.datetime "updated_at", null: false
    t.index ["assembly_id", "removed_at"], name: "index_part_installations_on_assembly_and_removed_at"
    t.index ["assembly_id"], name: "index_part_installations_on_assembly_id"
    t.index ["part_id", "removed_at"], name: "index_part_installations_on_part_id_and_removed_at"
    t.index ["part_id"], name: "index_active_part_installation_per_part", unique: true, where: "(removed_at IS NULL)"
    t.index ["part_id"], name: "index_part_installations_on_part_id"
  end

  create_table "parts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "function_id", null: false
    t.string "internal_number"
    t.string "manufacturer"
    t.string "model", null: false
    t.text "notes"
    t.string "serial_number"
    t.string "state", default: "available", null: false
    t.datetime "updated_at", null: false
    t.index ["function_id"], name: "index_parts_on_function_id"
    t.index ["internal_number"], name: "index_parts_on_internal_number", unique: true
    t.index ["manufacturer", "serial_number"], name: "index_parts_on_manufacturer_and_serial_number", unique: true, where: "((serial_number IS NOT NULL) AND ((serial_number)::text <> ''::text))"
  end

  create_table "push_devices", force: :cascade do |t|
    t.bigint "app_token_id", null: false
    t.string "token", null: false
    t.string "platform", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["app_token_id"], name: "index_push_devices_on_app_token_id", unique: true
    t.index ["token"], name: "index_push_devices_on_token", unique: true
  end

  create_table "recorder_claims", force: :cascade do |t|
    t.bigint "embedded_controller_id", null: false
    t.bigint "user_id", null: false
    t.bigint "recorder_ownership_id"
    t.string "token", null: false
    t.text "key_ciphertext"
    t.datetime "expires_at", null: false
    t.datetime "confirmed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id"], name: "index_recorder_claims_on_embedded_controller_id"
    t.index ["recorder_ownership_id"], name: "index_recorder_claims_on_recorder_ownership_id"
    t.index ["token"], name: "index_recorder_claims_on_token", unique: true
    t.index ["user_id"], name: "index_recorder_claims_on_user_id"
  end

  create_table "recorder_connections", force: :cascade do |t|
    t.bigint "embedded_controller_id", null: false
    t.datetime "last_seen_at", null: false
    t.string "observer_id", null: false
    t.string "transport", null: false
    t.bigint "user_id", null: false
    t.index ["embedded_controller_id"], name: "index_recorder_connections_on_embedded_controller_id"
    t.index ["last_seen_at"], name: "index_recorder_connections_on_last_seen_at"
    t.index ["user_id", "observer_id", "transport", "embedded_controller_id"], name: "index_recorder_connections_on_observer", unique: true
    t.index ["user_id"], name: "index_recorder_connections_on_user_id"
  end

  create_table "recorder_ownerships", force: :cascade do |t|
    t.bigint "embedded_controller_id", null: false
    t.bigint "user_id", null: false
    t.string "name", null: false
    t.datetime "linked_at", null: false
    t.datetime "unlinked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id"], name: "index_recorder_ownerships_on_embedded_controller_id"
    t.index ["embedded_controller_id"], name: "one_owner_per_recorder", unique: true, where: "(unlinked_at IS NULL)"
    t.index ["user_id"], name: "index_recorder_ownerships_on_user_id"
  end

  create_table "sensor_samples", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.float "elapsed_seconds"
    t.bigint "fdr_recording_id"
    t.bigint "fdr_sequence"
    t.bigint "fdr_timestamp_us"
    t.bigint "flight_id", null: false
    t.json "readings"
    t.datetime "recorded_at"
    t.string "sensor_type"
    t.bigint "source_blob_id"
    t.datetime "updated_at", null: false
    t.index ["fdr_recording_id", "fdr_sequence"], name: "index_sensor_samples_on_fdr_recording_id_and_fdr_sequence", unique: true, where: "(fdr_recording_id IS NOT NULL)"
    t.index ["flight_id", "elapsed_seconds"], name: "index_sensor_samples_on_flight_id_and_elapsed_seconds"
    t.index ["flight_id", "sensor_type"], name: "index_sensor_samples_on_flight_id_and_sensor_type"
    t.index ["flight_id"], name: "index_sensor_samples_on_flight_id"
    t.index ["source_blob_id"], name: "index_sensor_samples_on_source_blob_id", where: "(source_blob_id IS NOT NULL)"
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "ip_address"
    t.datetime "otp_verified_at"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "signal_batches", force: :cascade do |t|
    t.string "checksum"
    t.datetime "created_at", null: false
    t.datetime "first_received_at"
    t.datetime "last_received_at"
    t.json "payload", default: {}, null: false
    t.integer "sequence", null: false
    t.bigint "signal_session_id", null: false
    t.datetime "updated_at", null: false
    t.index ["signal_session_id", "id"], name: "index_signal_batches_for_materialization"
    t.index ["signal_session_id", "sequence"], name: "index_signal_batches_on_signal_session_id_and_sequence", unique: true
    t.index ["signal_session_id"], name: "index_signal_batches_on_signal_session_id"
  end

  create_table "signal_presences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "embedded_controller_id", null: false
    t.datetime "last_seen_at"
    t.json "status", default: {}, null: false
    t.datetime "updated_at", null: false
    t.index ["embedded_controller_id"], name: "index_signal_presences_on_embedded_controller_id", unique: true
    t.index ["last_seen_at"], name: "index_signal_presences_on_last_seen_at"
  end

  create_table "signal_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "ended_at"
    t.bigint "flight_id"
    t.integer "last_acknowledged_sequence", default: -1, null: false
    t.string "materialization_status", default: "complete", null: false
    t.bigint "materialized_batch_id", default: 0, null: false
    t.integer "mavlink_component_id"
    t.integer "mavlink_system_id"
    t.datetime "started_at", null: false
    t.json "station_metadata", default: {}, null: false
    t.string "status", default: "live", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "uuid", null: false
    t.string "gateway_token_digest"
    t.datetime "gateway_seen_at"
    t.datetime "stop_requested_at"
    t.index ["flight_id"], name: "index_signal_sessions_on_flight_id"
    t.index ["status"], name: "index_signal_sessions_on_status"
    t.index ["user_id"], name: "index_signal_sessions_on_user_id"
    t.index ["uuid"], name: "index_signal_sessions_on_uuid", unique: true
    t.check_constraint "materialization_status::text = ANY (ARRAY['pending'::character varying::text, 'complete'::character varying::text, 'failed'::character varying::text])", name: "signal_materialization_status"
  end

  create_table "signal_stations", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "key", null: false
    t.boolean "ready", default: false, null: false
    t.string "device_id"
    t.string "aircraft_label"
    t.datetime "seen_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "environment", default: "sky", null: false
    t.decimal "tunnel_glide_ratio", precision: 4, scale: 2
    t.index ["key"], name: "index_signal_stations_on_key", unique: true
    t.index ["seen_at"], name: "index_signal_stations_on_seen_at"
    t.index ["user_id"], name: "index_signal_stations_on_user_id"
    t.check_constraint "environment::text = ANY (ARRAY['sky'::character varying, 'tunnel'::character varying]::text[])", name: "signal_stations_environment_check"
  end

  create_table "solid_cable_messages", force: :cascade do |t|
    t.binary "channel", null: false
    t.bigint "channel_hash", null: false
    t.datetime "created_at", null: false
    t.binary "payload", null: false
    t.index ["channel"], name: "index_solid_cable_messages_on_channel"
    t.index ["channel_hash"], name: "index_solid_cable_messages_on_channel_hash"
    t.index ["created_at"], name: "index_solid_cable_messages_on_created_at"
  end

  create_table "solid_cache_entries", force: :cascade do |t|
    t.integer "byte_size", null: false
    t.datetime "created_at", null: false
    t.binary "key", null: false
    t.bigint "key_hash", null: false
    t.binary "value", null: false
    t.index ["byte_size"], name: "index_solid_cache_entries_on_byte_size"
    t.index ["key_hash", "byte_size"], name: "index_solid_cache_entries_on_key_hash_and_byte_size"
    t.index ["key_hash"], name: "index_solid_cache_entries_on_key_hash", unique: true
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.string "concurrency_key", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "error"
    t.bigint "job_id", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "active_job_id"
    t.text "arguments"
    t.string "class_name", null: false
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "finished_at"
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at"
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "queue_name", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "hostname"
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.text "metadata"
    t.string "name", null: false
    t.integer "pid", null: false
    t.bigint "supervisor_id"
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.datetime "run_at", null: false
    t.string "task_key", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.text "arguments"
    t.string "class_name"
    t.string "command", limit: 2048
    t.datetime "created_at", null: false
    t.text "description"
    t.string "key", null: false
    t.integer "priority", default: 0
    t.string "queue_name"
    t.string "schedule", null: false
    t.boolean "static", default: true, null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.integer "value", default: 1, null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "test_flight_actions", force: :cascade do |t|
    t.bigint "test_flight_id", null: false
    t.string "uid", null: false
    t.string "kind", null: false
    t.string "block"
    t.integer "phase"
    t.string "emergency_code"
    t.text "reason"
    t.string "signer_name", null: false
    t.datetime "occurred_at", null: false
    t.datetime "undone_at"
    t.bigint "recorded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["recorded_by_id"], name: "index_test_flight_actions_on_recorded_by_id"
    t.index ["test_flight_id", "uid"], name: "index_test_flight_actions_on_test_flight_id_and_uid", unique: true
  end

  create_table "test_flight_results", force: :cascade do |t|
    t.bigint "test_flight_id", null: false
    t.integer "item", null: false
    t.string "result", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["test_flight_id", "item"], name: "index_test_flight_results_on_test_flight_id_and_item", unique: true
  end

  create_table "test_flights", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.bigint "flight_id"
    t.string "uid", null: false
    t.integer "number", null: false
    t.datetime "started_at", null: false
    t.string "checklist_version", null: false
    t.string "emergency_version"
    t.string "seat_setting", default: "", null: false
    t.jsonb "crew", default: {}, null: false
    t.integer "items", default: [], null: false, array: true
    t.string "drop_altitude"
    t.text "exit_quality"
    t.text "feeling"
    t.text "findings"
    t.string "debriefed_by"
    t.datetime "debriefed_at"
    t.bigint "recorded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_id"], name: "index_test_flights_on_flight_id", unique: true
    t.index ["flight_operation_id", "number"], name: "index_test_flights_on_flight_operation_id_and_number", unique: true
    t.index ["flight_operation_id", "uid"], name: "index_test_flights_on_flight_operation_id_and_uid", unique: true
    t.index ["recorded_by_id"], name: "index_test_flights_on_recorded_by_id"
  end

  create_table "track_points", force: :cascade do |t|
    t.float "altitude_m"
    t.float "course_accuracy_deg"
    t.datetime "created_at", null: false
    t.float "distance_from_start_m"
    t.float "elapsed_seconds"
    t.bigint "fdr_recording_id"
    t.bigint "fdr_sequence"
    t.bigint "fdr_timestamp_us"
    t.bigint "flight_id", null: false
    t.float "glide_ratio"
    t.integer "gps_fix"
    t.float "heading_deg"
    t.float "horizontal_accuracy_m"
    t.float "horizontal_speed_mps"
    t.float "lat"
    t.float "lon"
    t.datetime "recorded_at"
    t.integer "satellite_count"
    t.bigint "source_blob_id"
    t.float "speed_accuracy_mps"
    t.datetime "updated_at", null: false
    t.float "vel_d_mps"
    t.float "vel_e_mps"
    t.float "vel_n_mps"
    t.float "vertical_accuracy_m"
    t.float "vertical_speed_mps"
    t.index ["fdr_recording_id", "fdr_sequence"], name: "index_track_points_on_fdr_recording_id_and_fdr_sequence", unique: true, where: "(fdr_recording_id IS NOT NULL)"
    t.index ["flight_id", "elapsed_seconds"], name: "index_track_points_on_flight_id_and_elapsed_seconds"
    t.index ["flight_id", "recorded_at"], name: "index_track_points_on_flight_id_and_recorded_at"
    t.index ["flight_id"], name: "index_track_points_on_flight_id"
    t.index ["source_blob_id"], name: "index_track_points_on_source_blob_id", where: "(source_blob_id IS NOT NULL)"
  end

  create_table "tunnel_videos", force: :cascade do |t|
    t.bigint "flight_id"
    t.string "media_token", null: false
    t.string "filename", null: false
    t.string "source_url", null: false
    t.string "camera", null: false
    t.integer "clip_number"
    t.datetime "timeslot_at"
    t.datetime "recorded_at", null: false
    t.float "duration_seconds"
    t.string "status", default: "pending", null: false
    t.string "match_method"
    t.text "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["flight_id"], name: "index_tunnel_videos_on_flight_id"
    t.index ["media_token"], name: "index_tunnel_videos_on_media_token", unique: true
    t.index ["recorded_at"], name: "index_tunnel_videos_on_recorded_at"
    t.index ["status"], name: "index_tunnel_videos_on_status"
  end

  create_table "user_certifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "code", null: false
    t.bigint "granted_by_id", null: false
    t.bigint "revoked_by_id"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["granted_by_id"], name: "index_user_certifications_on_granted_by_id"
    t.index ["revoked_by_id"], name: "index_user_certifications_on_revoked_by_id"
    t.index ["user_id", "code"], name: "index_active_user_certifications", unique: true, where: "(revoked_at IS NULL)"
    t.index ["user_id"], name: "index_user_certifications_on_user_id"
    t.check_constraint "(revoked_at IS NULL) = (revoked_by_id IS NULL)", name: "certification_revocation_complete"
  end

  create_table "users", force: :cascade do |t|
    t.decimal "cg_setting", precision: 3, scale: 1
    t.datetime "created_at", null: false
    t.datetime "disabled_at"
    t.string "email_address", null: false
    t.string "first_name"
    t.integer "height_cm"
    t.datetime "invitation_accepted_at"
    t.datetime "invitation_sent_at"
    t.string "last_name"
    t.integer "member_number"
    t.datetime "membership_started_at"
    t.string "membership_tier"
    t.datetime "membership_welcomed_at"
    t.datetime "otp_enabled_at"
    t.datetime "otp_last_verified_at"
    t.text "otp_secret_ciphertext"
    t.string "password_digest"
    t.string "role", default: "user", null: false
    t.decimal "tunnel_glide_ratio", precision: 3, scale: 2
    t.integer "tunnel_speed_kmh"
    t.datetime "updated_at", null: false
    t.decimal "weight_kg", precision: 4, scale: 1
    t.datetime "wing_settings_updated_at"
    t.datetime "email_code_issued_at"
    t.integer "email_code_failures", default: 0, null: false
    t.index ["disabled_at"], name: "index_users_on_disabled_at"
    t.index ["email_address"], name: "index_users_on_email_address", unique: true
    t.index ["member_number"], name: "index_users_on_member_number", unique: true, where: "(member_number <> 0)"
    t.index ["membership_tier"], name: "index_users_on_membership_tier"
    t.index ["role"], name: "index_users_on_role"
    t.check_constraint "member_number IS NULL OR member_number >= 0 AND (member_number <> 0 OR membership_tier IS NOT NULL AND membership_tier::text = 'core_team'::text)", name: "users_member_number_range_and_zero_tier"
  end

  create_table "wifi_credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "created_by_id", null: false
    t.datetime "last_used_at"
    t.text "password_ciphertext", null: false
    t.string "security", null: false
    t.string "ssid", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_wifi_credentials_on_created_by_id"
    t.index ["ssid"], name: "index_wifi_credentials_on_ssid", unique: true
  end

  create_table "wing_releases", force: :cascade do |t|
    t.bigint "flight_operation_id", null: false
    t.bigint "assembly_id"
    t.string "uid", null: false
    t.string "signer_name", null: false
    t.datetime "released_at", null: false
    t.string "seat_setting", default: "", null: false
    t.text "remarks", default: "", null: false
    t.bigint "recorded_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "aircraft_id"
    t.string "configuration_digest"
    t.index ["aircraft_id"], name: "index_wing_releases_on_aircraft_id"
    t.index ["assembly_id", "released_at"], name: "index_wing_releases_on_assembly_id_and_released_at"
    t.index ["assembly_id"], name: "index_wing_releases_on_assembly_id"
    t.index ["flight_operation_id", "uid"], name: "index_wing_releases_on_flight_operation_id_and_uid", unique: true
    t.index ["flight_operation_id"], name: "index_wing_releases_on_flight_operation_id"
    t.index ["recorded_by_id"], name: "index_wing_releases_on_recorded_by_id"
  end

  create_table "wing_returns", force: :cascade do |t|
    t.bigint "assembly_id"
    t.bigint "flight_id"
    t.string "flight_code", null: false
    t.datetime "returned_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "aircraft_id"
    t.index ["aircraft_id"], name: "index_wing_returns_on_aircraft_id"
    t.index ["assembly_id", "returned_at"], name: "index_wing_returns_on_assembly_id_and_returned_at"
    t.index ["assembly_id"], name: "index_wing_returns_on_assembly_id"
    t.index ["flight_id"], name: "index_wing_returns_on_flight_id", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "app_tokens", "users"
  add_foreign_key "assemblies", "assemblies", column: "parent_id"
  add_foreign_key "assemblies", "fdr_functional_configurations"
  add_foreign_key "checklist_versions", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "device_activities", "embedded_controllers"
  add_foreign_key "device_activities", "users", column: "actor_id"
  add_foreign_key "embedded_controllers", "parts"
  add_foreign_key "fdr_board_installations", "assemblies"
  add_foreign_key "fdr_board_installations", "embedded_controllers"
  add_foreign_key "fdr_import_commands", "embedded_controllers"
  add_foreign_key "fdr_import_commands", "users", column: "requested_by_id"
  add_foreign_key "fdr_recording_commands", "embedded_controllers"
  add_foreign_key "fdr_recording_commands", "users", column: "requested_by_id"
  add_foreign_key "fdr_recordings", "users"
  add_foreign_key "fdr_system_memberships", "assemblies", column: "module_assembly_id"
  add_foreign_key "fdr_system_memberships", "assemblies", column: "system_assembly_id"
  add_foreign_key "fdr_wifi_profiles", "embedded_controllers"
  add_foreign_key "fdr_wifi_profiles", "wifi_credentials"
  add_foreign_key "fdr_wifi_uploads", "embedded_controllers"
  add_foreign_key "fdr_wifi_uploads", "flight_imports"
  add_foreign_key "feedbacks", "users"
  add_foreign_key "firmware_publications", "users", column: "publisher_id"
  add_foreign_key "flight_activities", "app_tokens", on_delete: :cascade
  add_foreign_key "flight_activities", "flights", on_delete: :cascade
  add_foreign_key "flight_comments", "flights"
  add_foreign_key "flight_comments", "users"
  add_foreign_key "flight_debriefs", "flight_comments"
  add_foreign_key "flight_debriefs", "flights"
  add_foreign_key "flight_debriefs", "users"
  add_foreign_key "flight_folder_memberships", "flight_folders", on_delete: :cascade
  add_foreign_key "flight_folder_memberships", "users", on_delete: :cascade
  add_foreign_key "flight_folders", "flight_operations", on_delete: :nullify
  add_foreign_key "flight_folders", "users"
  add_foreign_key "flight_imports", "aircraft"
  add_foreign_key "flight_imports", "flights", column: "target_flight_id"
  add_foreign_key "flight_imports", "users"
  add_foreign_key "flight_notifications", "flight_operations", on_delete: :cascade
  add_foreign_key "flight_notifications", "users", on_delete: :cascade
  add_foreign_key "flight_operation_checks", "checklist_versions"
  add_foreign_key "flight_operation_checks", "flight_operations"
  add_foreign_key "flight_operation_checks", "flights", on_delete: :cascade
  add_foreign_key "flight_operation_checks", "users", column: "recorded_by_id", on_delete: :nullify
  add_foreign_key "flight_operation_crew_members", "flight_operations"
  add_foreign_key "flight_operation_crew_members", "users", on_delete: :nullify
  add_foreign_key "flight_operation_followers", "flight_operations", on_delete: :cascade
  add_foreign_key "flight_operation_followers", "users", on_delete: :cascade
  add_foreign_key "flight_operations", "aircraft"
  add_foreign_key "flight_operations", "checklist_versions"
  add_foreign_key "flight_operations", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "flight_procedure_approvals", "flight_operations"
  add_foreign_key "flight_procedure_approvals", "users", column: "recorded_by_id", on_delete: :nullify
  add_foreign_key "flight_weathers", "flights", on_delete: :cascade
  add_foreign_key "flights", "aircraft"
  add_foreign_key "flights", "assemblies", column: "fdr_id"
  add_foreign_key "flights", "checklist_versions"
  add_foreign_key "flights", "flight_folders", column: "folder_id", on_delete: :nullify
  add_foreign_key "flights", "flight_folders", column: ["folder_id", "campaign_key"], primary_key: ["id", "campaign_key"]
  add_foreign_key "flights", "flight_imports"
  add_foreign_key "flights", "flight_operations"
  add_foreign_key "flights", "users"
  add_foreign_key "flights", "users", column: "pilot_id"
  add_foreign_key "imu_checks", "embedded_controllers"
  add_foreign_key "imu_checks", "flights"
  add_foreign_key "imu_checks", "imu_checks", column: "calibration_id"
  add_foreign_key "imu_checks", "users"
  add_foreign_key "installations", "aircraft"
  add_foreign_key "lite_recording_uploads", "embedded_controllers"
  add_foreign_key "lite_recording_uploads", "flight_imports"
  add_foreign_key "lite_recording_uploads", "recorder_ownerships"
  add_foreign_key "lite_recording_uploads", "users"
  add_foreign_key "operator_events", "flights"
  add_foreign_key "operator_events", "signal_sessions"
  add_foreign_key "part_installations", "assemblies"
  add_foreign_key "part_installations", "parts"
  add_foreign_key "parts", "functions"
  add_foreign_key "push_devices", "app_tokens", on_delete: :cascade
  add_foreign_key "recorder_claims", "embedded_controllers"
  add_foreign_key "recorder_claims", "recorder_ownerships"
  add_foreign_key "recorder_claims", "users"
  add_foreign_key "recorder_connections", "embedded_controllers"
  add_foreign_key "recorder_connections", "users"
  add_foreign_key "recorder_ownerships", "embedded_controllers"
  add_foreign_key "recorder_ownerships", "users"
  add_foreign_key "sensor_samples", "active_storage_blobs", column: "source_blob_id"
  add_foreign_key "sensor_samples", "fdr_recordings"
  add_foreign_key "sensor_samples", "flights"
  add_foreign_key "sessions", "users"
  add_foreign_key "signal_batches", "signal_sessions"
  add_foreign_key "signal_presences", "embedded_controllers"
  add_foreign_key "signal_sessions", "flights"
  add_foreign_key "signal_sessions", "users"
  add_foreign_key "signal_stations", "users"
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "test_flight_actions", "test_flights"
  add_foreign_key "test_flight_actions", "users", column: "recorded_by_id", on_delete: :nullify
  add_foreign_key "test_flight_results", "test_flights"
  add_foreign_key "test_flights", "flight_operations"
  add_foreign_key "test_flights", "flights", on_delete: :nullify
  add_foreign_key "test_flights", "users", column: "recorded_by_id", on_delete: :nullify
  add_foreign_key "track_points", "active_storage_blobs", column: "source_blob_id"
  add_foreign_key "track_points", "fdr_recordings"
  add_foreign_key "track_points", "flights"
  add_foreign_key "tunnel_videos", "flights"
  add_foreign_key "user_certifications", "users"
  add_foreign_key "user_certifications", "users", column: "granted_by_id"
  add_foreign_key "user_certifications", "users", column: "revoked_by_id"
  add_foreign_key "wifi_credentials", "users", column: "created_by_id"
  add_foreign_key "wing_releases", "aircraft"
  add_foreign_key "wing_releases", "assemblies"
  add_foreign_key "wing_releases", "flight_operations"
  add_foreign_key "wing_releases", "users", column: "recorded_by_id", on_delete: :nullify
  add_foreign_key "wing_returns", "aircraft"
  add_foreign_key "wing_returns", "assemblies"
  add_foreign_key "wing_returns", "flights", on_delete: :nullify
end
