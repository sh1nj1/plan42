resources :attachments, :file_drops, only: [ :create ], module: :creatives
resources :ppt_previews, only: :show, module: :creatives
# Topic loop runs share this nesting (drawn here to keep routes.rb flat).
draw :creative_loop_runs
