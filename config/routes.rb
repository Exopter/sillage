Rails.application.routes.draw do
  host_list = ->(key, fallback) do
    value = ENV[key].presence || fallback
    value.split(",").map { |host| host.strip }.reject(&:empty?)
  end

  landing_hosts = host_list.call("SILLAGE_LANDING_HOSTS", "landing.localhost,exopter.com")

  # Define your application routes per the DSL in https://guides.rubyonrails.org/routing.html

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
  get "ready" => "readiness#show", as: :readiness if ActiveModel::Type::Boolean.new.cast(ENV.fetch("MONITORING_ENABLED", "false"))

  constraints ->(request) { landing_hosts.include?(request.host) } do
    root "landing#show", as: :landing_root
    get "preview" => "landing#preview", as: :landing_preview
    get "privacy" => "site_pages#privacy", as: :site_privacy
    get "support" => "site_pages#support", as: :site_support
    get "legal" => "site_pages#legal", as: :site_legal
  end

  resource :session, only: %i[new create destroy]
  resource :profile, only: %i[show update]
  delete "logout" => "sessions#destroy", as: :logout
  resources :passwords, param: :token, only: %i[new create edit update]
  resource :email_verification, only: %i[new create], path: "verify-email"
  resources :invitations, param: :token, only: %i[edit update]

  namespace :two_factor do
    resource :setup, only: %i[new create]
    resource :challenge, only: %i[new create]
  end

  scope module: :flight_club, path: "flight-club" do
    get "/" => "memberships#show", as: :flight_club
    resource :welcome, only: %i[show update], as: :flight_club_welcome
  end

  root "flights#index"
  resources :feedbacks, only: %i[new create]
  get "hangar" => "hangar/aircraft#index", as: :hangar
  get "signal" => "signal#index", as: :signal
  get "remote" => "remote#show", as: :remote
  get "remote/state" => "remote#state", as: :remote_state
  post "remote/station" => "remote#station", as: :remote_station
  post "remote/flights" => "remote#create", as: :remote_flights
  delete "remote/flights/:id" => "remote#cancel", as: :remote_flight
  post "remote/flights/:id/end" => "remote#finish", as: :end_remote_flight
  get "remote/flights/:id/debrief" => "remote#debrief", as: :debrief_remote_flight
  get "forge" => "forge/fdrs#index", as: :forge
  get "core" => "core/users#index", as: :core

  scope module: :hangar, path: "hangar", as: "hangar" do
    resources :aircraft do
      resources :installations, only: :create
    end
    resources :installations, only: :destroy
    resources :parts
    resources :assemblies do
      member do
        post :install_part
        delete "parts/:part_id", action: :remove_part, as: :remove_part
        patch "parts/:part_id/replace", action: :replace_part, as: :replace_part
        post :attach_assembly
        delete "assemblies/:child_id", action: :detach_assembly, as: :detach_assembly
      end
    end
    resources :functions
    resources :fdr_functional_configurations, path: "configuration/exofdr-functional-configurations"
  end

  resources :signal_sessions, only: :create do
    post :retry_processing, on: :member
    resource :radio_history, only: :show, path: "radio", controller: "signal_radio_histories"
  end
  resources :flights, only: [] do
    resource :imu_check, only: :show, path: "preflight"
  end

  scope module: :forge, path: "forge", as: "forge" do
    resources :firmware, only: %i[index create destroy]
    resources :fdrs, only: %i[index show update] do
      member do
        get :calibration
        get :parts
        get :files
        get :connectivity
        get :activity
      end
      resources :fdr_wifi_profiles, only: %i[create update destroy], path: "wifi-profiles" do
        member { patch :move }
      end
    end
    resources :wifi_credentials, only: :update, path: "wifi-credentials"
  end

  namespace :core do
    resources :feedbacks, only: %i[index update]
    resources :users, only: %i[index new create edit update destroy] do
      resources :certifications, only: %i[index create destroy]
      member do
        post :resend_invitation
        patch :disable
        patch :enable
        patch :reset_two_factor
      end
    end
  end

  namespace :api do
    # Exopter mobile app.
    namespace :app do
      namespace :v1 do
        resource :session, only: :create
        resource :registration, only: :create do
          post :verify
        end
        resource :two_factor_session, only: :create, path: "two-factor-session"
        delete "tokens/current", to: "tokens#destroy", as: :current_token
        resource :push_device, only: :update, path: "push-device"
        resource :flight_activity, only: :update, path: "flight-activity"
        resource :account, only: %i[show destroy] do
          get :avatar
        end
        resources :recorders, only: %i[index update destroy] do
          collection do
            resources :claims, only: :create, module: :recorders, as: :recorder_claims, param: :claim_id do
              post :confirm, on: :member
            end
          end
          put "recordings/:file_id", to: "recorders/recordings#update", as: :recording
        end
        resources :flight_operations, only: %i[index show update], path: "flight-operations"
        resources :field_campaigns, only: %i[index show update], path: "field-campaigns" do
          get "avatars/:avatar_id", action: :avatar, as: :avatar, on: :member
          get "display-pass", action: :display_pass, as: :display_pass, on: :member
        end
        resources :imu_zeros, only: :create, path: "imu-zeros"
        get "firmware/image", to: "firmware_releases#download", as: :firmware_image
        get "firmware/latest", to: "firmware_releases#latest", as: :latest_firmware
      end
    end

    namespace :v1 do
      resource :recorder_connections, only: :update, controller: "recorder_connections", path: "recorder-connections"
      get "recorder-connections", to: "recorder_connections#index"
      resource :signal_recorder_assignment, only: :create, path: "signal-recorder-assignment"
      resources :imu_checks, only: %i[index create], path: "imu-checks"
      resource :imu_zero, only: %i[create destroy], path: "imu-zero"
      resource :fdr_registration, only: %i[show create update], path: "fdr-registration"
      resource :fdr_live_telemetry, controller: "fdr_live_telemetry", only: :create, path: "fdr-live-telemetry"
      resource :fdr_sillage_heartbeat, only: :create, path: "fdr-sillage-heartbeat"
      resources :fdr_sillage_heartbeats, only: :index, path: "fdr-sillage-heartbeats"
      resources :fdr_import_commands, only: %i[index create], path: "fdr-import-commands"
      resources :fdr_recording_commands, only: :create, path: "fdr-recording-commands"
      resources :fdr_flight_commands, only: :create, path: "fdr-flight-commands"
      resources :fdr_mode_commands, only: :create, path: "fdr-mode-commands"
      resources :fdr_wifi_uploads, only: :create, param: :token, path: "fdr-wifi-uploads" do
        member do
          patch :chunk
          post :complete
        end
      end
      resource :fdr_authentication, only: :create, path: "fdr-authentication"
      resources :fdrs, only: [] do
        resource :initialization, controller: "fdr_initializations", only: %i[create update]
        resource :access_restoration, controller: "fdr_access_restorations", only: %i[create update], path: "access-restoration"
        resource :wifi_provisioning, controller: "fdr_wifi_provisionings", only: %i[create update], path: "wifi-provisioning"
      end
      resources :fdr_syncs, only: [ :create, :show ], path: "fdr-syncs"
      resources :signal_sessions, only: :create, param: :uuid do
        member do
          post :batches
          post :events
          patch :complete
          get :shared_state
          post :gateway
          post :request_stop
          post :close_disconnected
        end
      end
    end
  end

  resources :flight_imports, only: [ :new, :create, :show, :destroy ] do
    member { post :include_in_flights }
  end
  resources :flight_folders, except: :show, path: "flight-folders" do
    collection { get :member_search, path: "members" }
    member { patch :color, action: :update_color }
  end
  resources :flights do
    resource :weather, controller: "flight_weathers", only: %i[show edit update]
    resources :debriefs, controller: "flight_debriefs", only: %i[create show update destroy] do
      member do
        post :upload
        post :process_audio
        post :publish
        post :realtime
        post :checklist
        post :live
      end
    end
    resources :comments, controller: "flight_comments", only: [ :index, :create, :edit, :update, :destroy ]
    resources :video_uploads, controller: "flight_video_uploads", only: :create do
      member do
        post :sign
        post :complete
      end
    end
    resources :tunnel_videos, only: :destroy
    collection do
      get :preview
      delete :bulk_destroy
      post :bulk_action
      get :bulk_edit
      post :bulk_update
    end
  end
  resources :attachments, only: :show

  resource :checklist_configuration, path: "operations/configuration", only: %i[show update] do
    post :publish
    delete :discard
  end
  resources :flight_operations, path: "operations" do
    get :places, on: :collection
    member do
      get :state
      get :procedures
      get :checklist
      patch :crew
      patch :team
      get :team_search, path: "team/search"
      post :approve
      post :prepare, path: "prepare-flight"
      patch :update_checklist, path: "checklist-version"
      post :release
      patch :close
      patch :reopen
    end
    resources :checks, controller: "flight_operation_checks", only: %i[create destroy]
    resources :test_flights, only: %i[show update], path: "flights"
  end
end
