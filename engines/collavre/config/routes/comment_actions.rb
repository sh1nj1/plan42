# frozen_string_literal: true

get :quote_destination, on: :member

resource :resend, only: :create, module: :comments
resources :reactions, only: [ :create ], module: :comments
resource :activity_log, only: [ :show ], module: :comments
resources :proposals, only: [], module: :comments do
  member do
    post :apply
    post :reject
  end
end
resources :versions, only: [ :index, :destroy ], module: :comments do
  member do
    post :select
  end
end
