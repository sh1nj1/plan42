resources :llm_usages, only: :index, path: "settings/token-usage"
resource :local_agent_setup, only: :show, path: "settings/local-agent-setup" do
  post :installed
end
resources :agent_gateways, path: "settings/agent-gateways", except: :show do
  post :check, on: :member
  post :registration_token, on: :member
  post :revoke_tunnel, on: :member
end
