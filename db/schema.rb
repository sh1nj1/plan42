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

ActiveRecord::Schema[8.1].define(version: 2026_12_11_000001) do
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

  create_table "activity_logs", force: :cascade do |t|
    t.string "activity", null: false
    t.integer "comment_id"
    t.datetime "created_at", null: false
    t.integer "creative_id"
    t.json "log", default: {}, null: false
    t.integer "user_id"
    t.index ["comment_id"], name: "index_activity_logs_on_comment_id"
    t.index ["created_at"], name: "index_activity_logs_on_created_at"
    t.index ["creative_id"], name: "index_activity_logs_on_creative_id"
    t.index ["user_id"], name: "index_activity_logs_on_user_id"
  end

  create_table "agent_gateway_tunnel_chunks", force: :cascade do |t|
    t.integer "tunnel_job_id", null: false
    t.integer "seq", null: false
    t.binary "data", null: false
    t.datetime "created_at", null: false
    t.index ["tunnel_job_id", "seq"], name: "index_agent_gateway_tunnel_chunks_on_tunnel_job_id_and_seq", unique: true
  end

  create_table "agent_gateway_tunnel_jobs", force: :cascade do |t|
    t.integer "agent_gateway_id", null: false
    t.string "public_id", null: false
    t.integer "state", default: 0, null: false
    t.string "http_method", null: false
    t.string "path", null: false
    t.text "request_headers"
    t.text "request_body"
    t.integer "delivery_count", default: 0, null: false
    t.datetime "lease_expires_at"
    t.datetime "last_event_at"
    t.datetime "caller_seen_at", null: false
    t.integer "next_seq", default: 0, null: false
    t.integer "response_status"
    t.json "response_headers"
    t.string "error_message"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_gateway_id", "state", "id"], name: "idx_on_agent_gateway_id_state_id_a55e2943af"
    t.index ["agent_gateway_id"], name: "index_agent_gateway_tunnel_jobs_on_agent_gateway_id"
    t.index ["public_id"], name: "index_agent_gateway_tunnel_jobs_on_public_id", unique: true
    t.index ["state", "updated_at"], name: "index_agent_gateway_tunnel_jobs_on_state_and_updated_at"
  end

  create_table "agent_gateways", force: :cascade do |t|
    t.boolean "active", default: true, null: false
    t.text "admin_key", null: false
    t.string "base_url"
    t.text "completion_key"
    t.datetime "created_at", null: false
    t.boolean "desktop_managed", default: false, null: false
    t.datetime "health_checked_at"
    t.json "health_engines", default: {}, null: false
    t.string "health_error"
    t.integer "health_status", default: 0, null: false
    t.text "identity_secret"
    t.string "name", null: false
    t.integer "owner_id", null: false
    t.string "tenant_id", default: "collavre", null: false
    t.datetime "updated_at", null: false
    t.integer "workspace_mode", default: 0, null: false
    t.integer "connection_mode", default: 0, null: false
    t.string "tunnel_registration_token_digest"
    t.datetime "tunnel_registration_token_expires_at"
    t.string "tunnel_credential_digest"
    t.datetime "tunnel_registered_at"
    t.datetime "tunnel_last_seen_at"
    t.string "tunnel_client_name"
    t.string "tunnel_client_version"
    t.json "runtime_manifest", default: {}, null: false
    t.datetime "runtime_reported_at"
    t.index ["desktop_managed"], name: "index_agent_gateways_on_desktop_managed", unique: true, where: "desktop_managed"
    t.index ["owner_id", "name"], name: "index_agent_gateways_on_owner_id_and_name", unique: true
    t.index ["owner_id"], name: "index_agent_gateways_on_owner_id"
    t.index ["tunnel_credential_digest"], name: "index_agent_gateways_on_tunnel_credential_digest", unique: true
    t.index ["tunnel_registration_token_digest"], name: "index_agent_gateways_on_tunnel_registration_token_digest", unique: true
  end

  create_table "agent_subscriptions", force: :cascade do |t|
    t.integer "agent_id", null: false
    t.datetime "created_at", null: false
    t.datetime "last_seen_at", null: false
    t.string "session_id"
    t.string "token", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id", "session_id"], name: "index_agent_subscriptions_on_agent_id_and_session_id"
    t.index ["agent_id"], name: "index_agent_subscriptions_on_agent_id"
    t.index ["last_seen_at"], name: "index_agent_subscriptions_on_last_seen_at"
    t.index ["token"], name: "index_agent_subscriptions_on_token", unique: true
  end

  create_table "agent_workspaces", force: :cascade do |t|
    t.integer "agent_gateway_id", null: false
    t.integer "agent_id", null: false
    t.bigint "callback_access_token_id"
    t.text "callback_token", null: false
    t.datetime "created_at", null: false
    t.string "manifest_token", null: false
    t.string "manifest_token_digest", null: false
    t.string "proxy_credential_id"
    t.string "proxy_user_id"
    t.string "proxy_workspace_id"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["agent_gateway_id"], name: "index_agent_workspaces_on_agent_gateway_id"
    t.index ["agent_id", "agent_gateway_id"], name: "idx_agent_workspaces_shared", unique: true, where: "user_id IS NULL"
    t.index ["agent_id", "user_id", "agent_gateway_id"], name: "idx_agent_workspaces_per_user", unique: true, where: "user_id IS NOT NULL"
    t.index ["agent_id"], name: "index_agent_workspaces_on_agent_id"
    t.index ["callback_access_token_id"], name: "index_agent_workspaces_on_callback_access_token_id", unique: true
    t.index ["manifest_token_digest"], name: "index_agent_workspaces_on_manifest_token_digest", unique: true
    t.index ["user_id"], name: "index_agent_workspaces_on_user_id"
  end

  create_table "blob_access_flags", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.boolean "public_asset", default: false, null: false
    t.boolean "cdn_public", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["blob_id"], name: "index_blob_access_flags_on_blob_id", unique: true
  end

  create_table "calendar_events", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id"
    t.datetime "end_time", null: false
    t.string "google_event_id"
    t.string "html_link"
    t.datetime "start_time", null: false
    t.string "summary"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["creative_id"], name: "index_calendar_events_on_creative_id"
    t.index ["google_event_id"], name: "index_calendar_events_on_google_event_id", unique: true
    t.index ["user_id"], name: "index_calendar_events_on_user_id"
  end

  create_table "channels", force: :cascade do |t|
    t.json "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "dismissed_at"
    t.datetime "last_event_at"
    t.string "latest_label"
    t.string "latest_link"
    t.integer "pr_number"
    t.string "repo_full_name"
    t.integer "state", default: 0, null: false
    t.integer "topic_id", null: false
    t.string "type", null: false
    t.datetime "updated_at", null: false
    t.string "worktree_id"
    t.index ["dismissed_at"], name: "index_channels_on_dismissed_at"
    t.index ["topic_id", "worktree_id"], name: "index_channels_on_topic_preview_worktree", unique: true, where: "type = 'Collavre::PreviewChannel'"
    t.index ["topic_id"], name: "index_channels_on_topic_id"
    t.index ["type", "topic_id", "repo_full_name", "pr_number"], name: "index_channels_on_type_topic_repo_pr", unique: true
    t.index ["type"], name: "index_channels_on_type"
  end

  create_table "collavre_loop_runs", force: :cascade do |t|
    t.integer "topic_id", null: false
    t.integer "creative_id", null: false
    t.string "source", null: false
    t.bigint "rule_id"
    t.bigint "agent_id"
    t.string "state", null: false
    t.integer "iteration", default: 0, null: false
    t.integer "max", default: 10, null: false
    t.integer "cooldown", default: 10, null: false
    t.integer "generation"
    t.bigint "current_comment_id"
    t.text "goal"
    t.json "config", default: {}, null: false
    t.json "queued_dispatches"
    t.json "recovery"
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agent_id"], name: "index_collavre_loop_runs_on_agent_id"
    t.index ["creative_id"], name: "index_collavre_loop_runs_on_creative_id"
    t.index ["rule_id"], name: "index_collavre_loop_runs_on_rule_id"
    t.index ["source", "state"], name: "index_collavre_loop_runs_live_on_source_and_state", where: "archived_at IS NULL"
    t.index ["topic_id"], name: "index_collavre_loop_runs_on_topic_id"
    t.index ["topic_id"], name: "index_collavre_loop_runs_one_live_per_topic", unique: true, where: "archived_at IS NULL"
  end

  create_table "collavre_translation_translations", force: :cascade do |t|
    t.string "translatable_type", null: false
    t.integer "translatable_id", null: false
    t.string "target_locale", null: false
    t.string "source_digest", null: false
    t.string "source_lang"
    t.string "status", default: "pending", null: false
    t.text "content"
    t.string "llm_vendor"
    t.string "llm_model"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["translatable_type", "translatable_id", "target_locale", "source_digest"], name: "index_translations_on_source_and_locale", unique: true
  end

  create_table "comment_notification_deliveries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "delivery_key", null: false
    t.bigint "inbox_comment_id", null: false
    t.text "link"
    t.text "message", null: false
    t.integer "push_attempts"
    t.string "push_claim_token"
    t.datetime "push_claimed_at"
    t.datetime "push_enqueued_at"
    t.string "push_state"
    t.bigint "recipient_id", null: false
    t.text "title"
    t.datetime "updated_at", null: false
    t.integer "workflow_execution_id"
    t.index ["delivery_key"], name: "index_comment_notification_deliveries_on_delivery_key", unique: true
    t.index ["push_enqueued_at", "push_claimed_at"], name: "index_comment_notification_deliveries_pending"
    t.index ["push_state", "push_claimed_at"], name: "workflow_push_recovery"
    t.index ["workflow_execution_id"], name: "index_comment_notification_deliveries_on_workflow_execution_id"
  end

  create_table "comment_reactions", force: :cascade do |t|
    t.integer "comment_id", null: false
    t.datetime "created_at", null: false
    t.string "emoji", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["comment_id", "user_id", "emoji"], name: "index_comment_reactions_on_comment_id_and_user_id_and_emoji", unique: true
    t.index ["comment_id"], name: "index_comment_reactions_on_comment_id"
    t.index ["emoji", "comment_id"], name: "index_comment_reactions_on_emoji_and_comment_id"
    t.index ["user_id"], name: "index_comment_reactions_on_user_id"
  end

  create_table "comment_read_pointers", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "last_read_comment_id"
    t.integer "topic_id"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["creative_id", "last_read_comment_id"], name: "index_comment_read_pointers_on_creative_and_watermark"
    t.index ["creative_id"], name: "index_comment_read_pointers_on_creative_id"
    t.index ["topic_id"], name: "index_comment_read_pointers_on_topic_id"
    t.index ["user_id", "creative_id", "topic_id"], name: "index_comment_read_pointers_on_user_creative_and_topic", unique: true
    t.index ["user_id", "creative_id"], name: "index_comment_read_pointers_on_legacy_pointer", unique: true, where: "topic_id IS NULL"
    t.index ["user_id"], name: "index_comment_read_pointers_on_user_id"
  end

  create_table "comment_snapshots", force: :cascade do |t|
    t.json "comments_data", default: [], null: false
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.string "operation", null: false
    t.datetime "restored_at"
    t.integer "result_comment_id"
    t.integer "topic_id"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["creative_id", "operation"], name: "index_comment_snapshots_on_creative_id_and_operation"
    t.index ["creative_id"], name: "index_comment_snapshots_on_creative_id"
    t.index ["restored_at"], name: "index_comment_snapshots_on_restored_at"
    t.index ["result_comment_id"], name: "index_comment_snapshots_on_result_comment_id"
    t.index ["topic_id"], name: "index_comment_snapshots_on_topic_id"
    t.index ["user_id"], name: "index_comment_snapshots_on_user_id"
  end

  create_table "comment_versions", force: :cascade do |t|
    t.json "agent_run_options"
    t.integer "comment_id", null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.integer "review_comment_id"
    t.datetime "updated_at", null: false
    t.integer "version_number", null: false
    t.datetime "applied_at"
    t.integer "base_version_id"
    t.integer "proposal_comment_id"
    t.datetime "rejected_at"
    t.index ["comment_id", "version_number"], name: "index_comment_versions_on_comment_id_and_version_number", unique: true
    t.index ["comment_id"], name: "index_comment_versions_on_comment_id"
    t.index ["proposal_comment_id"], name: "index_comment_versions_on_proposal_comment_id"
    t.index ["review_comment_id"], name: "index_comment_versions_on_review_comment_id"
  end

  create_table "comments", force: :cascade do |t|
    t.text "action"
    t.datetime "action_executed_at"
    t.integer "action_executed_by_id"
    t.json "agent_run_options"
    t.integer "approver_id"
    t.boolean "async_approval_recovery_pending", default: false, null: false
    t.bigint "async_approval_task_id"
    t.integer "comment_versions_count", default: 0, null: false
    t.text "content", null: false
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.string "notification_key"
    t.integer "notification_revision", default: 0, null: false
    t.boolean "private", default: false, null: false
    t.integer "quoted_comment_id"
    t.text "quoted_text"
    t.integer "review_type", limit: 1
    t.integer "selected_version_id"
    t.integer "task_id"
    t.datetime "topic_assigned_at", null: false
    t.boolean "topic_concurrency_defer", default: false, null: false
    t.integer "topic_id"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.string "waiting_notice_scope"
    t.integer "waiting_notice_task_id"
    t.integer "quoted_creative_id"
    t.datetime "deleting_at"
    t.json "quote_anchors"
    t.string "inline_anchor"
    t.integer "inline_base_version_id"
    t.integer "inline_root_id"
    t.index ["action_executed_by_id"], name: "index_comments_on_action_executed_by_id"
    t.index ["approver_id"], name: "index_comments_on_approver_id"
    t.index ["async_approval_recovery_pending"], name: "index_comments_on_pending_async_approval"
    t.index ["async_approval_task_id"], name: "index_comments_on_async_approval_task_id"
    t.index ["creative_id", "created_at"], name: "index_comments_on_creative_id_and_created_at"
    t.index ["creative_id", "id"], name: "index_comments_on_creative_id_and_id"
    t.index ["creative_id", "private", "approver_id", "topic_id"], name: "index_comments_on_creative_private_approver_id_and_topic"
    t.index ["creative_id", "private", "id"], name: "index_comments_on_creative_id_and_private_and_id"
    t.index ["creative_id", "private", "topic_id", "id"], name: "index_comments_on_creative_topic_private_and_id"
    t.index ["creative_id", "private", "user_id", "topic_id"], name: "index_comments_on_creative_private_user_id_and_topic"
    t.index ["creative_id"], name: "index_comments_on_creative_id"
    t.index ["notification_key"], name: "index_comments_on_notification_key", unique: true, where: "notification_key IS NOT NULL"
    t.index ["quoted_comment_id", "inline_anchor"], name: "index_comments_on_inline_thread"
    t.index ["quoted_comment_id"], name: "index_comments_on_quoted_comment_id"
    t.index ["quoted_creative_id"], name: "index_comments_on_quoted_creative_id"
    t.index ["selected_version_id"], name: "index_comments_on_selected_version_id"
    t.index ["task_id"], name: "index_comments_on_task_id"
    t.index ["topic_id", "topic_assigned_at"], name: "index_comments_on_topic_and_assigned_at"
    t.index ["topic_id"], name: "index_comments_on_topic_id"
    t.index ["user_id"], name: "index_comments_on_user_id"
    t.check_constraint "quoted_comment_id IS NULL OR quoted_creative_id IS NULL", name: "comments_single_quote_target"
  end

  create_table "contacts", force: :cascade do |t|
    t.integer "contact_user_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["contact_user_id"], name: "index_contacts_on_contact_user_id"
    t.index ["user_id", "contact_user_id"], name: "index_contacts_on_user_id_and_contact_user_id", unique: true
    t.index ["user_id"], name: "index_contacts_on_user_id"
  end

  create_table "creative_change_sets", force: :cascade do |t|
    t.string "actor_kind", null: false
    t.integer "anchor_creative_id"
    t.string "anchor_source"
    t.datetime "applied_at"
    t.string "change_group_token"
    t.datetime "created_at", null: false
    t.string "origin", null: false
    t.integer "reverted_by_id"
    t.integer "reverts_id"
    t.string "status", default: "applied", null: false
    t.text "summary"
    t.integer "task_id"
    t.integer "topic_id"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["anchor_creative_id", "created_at"], name: "idx_on_anchor_creative_id_created_at_15aafa2718"
    t.index ["change_group_token", "user_id"], name: "index_creative_change_sets_on_change_group_token_and_user_id"
    t.index ["reverts_id"], name: "index_creative_change_sets_on_reverts_id"
    t.index ["status"], name: "index_creative_change_sets_on_status"
    t.index ["task_id"], name: "index_creative_change_sets_on_task_id"
    t.index ["user_id", "status", "actor_kind"], name: "index_creative_change_sets_on_actor_lookup"
  end

  create_table "creative_changes", force: :cascade do |t|
    t.json "after", default: {}, null: false
    t.json "before", default: {}, null: false
    t.json "conflict", default: {}, null: false
    t.datetime "created_at", null: false
    t.integer "creative_change_set_id", null: false
    t.integer "creative_id", null: false
    t.string "operation", null: false
    t.integer "position", default: 0, null: false
    t.integer "previous_parent_id"
    t.datetime "updated_at", null: false
    t.index ["creative_change_set_id", "creative_id"], name: "idx_creative_changes_on_set_and_creative", unique: true
    t.index ["creative_change_set_id"], name: "index_creative_changes_on_creative_change_set_id"
    t.index ["creative_id", "id"], name: "index_creative_changes_on_creative_id_and_id"
    t.index ["previous_parent_id"], name: "index_creative_changes_on_previous_parent_id"
  end

  create_table "creative_hierarchies", id: false, force: :cascade do |t|
    t.integer "ancestor_id", null: false
    t.integer "descendant_id", null: false
    t.integer "generations", null: false
    t.index ["ancestor_id", "descendant_id", "generations"], name: "creative_anc_desc_idx", unique: true
    t.index ["descendant_id"], name: "creative_desc_idx"
  end

  create_table "creative_shares", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "permission", default: 0, null: false
    t.integer "shared_by_id"
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["creative_id", "user_id"], name: "index_creative_shares_on_creative_id_and_user_id", unique: true
    t.index ["creative_id"], name: "index_creative_shares_on_creative_id"
    t.index ["creative_id"], name: "index_creative_shares_on_creative_id_public", unique: true, where: "user_id IS NULL"
    t.index ["shared_by_id"], name: "index_creative_shares_on_shared_by_id"
    t.index ["user_id"], name: "index_creative_shares_on_user_id"
  end

  create_table "creative_shares_caches", force: :cascade do |t|
    t.integer "creative_id", null: false
    t.integer "permission", null: false
    t.integer "source_share_id"
    t.integer "user_id"
    t.index ["creative_id", "user_id"], name: "index_creative_shares_caches_on_creative_id_and_user_id", unique: true
    t.index ["creative_id"], name: "index_creative_shares_caches_on_creative_id"
    t.index ["source_share_id"], name: "index_creative_shares_caches_on_source_share_id"
    t.index ["user_id", "permission"], name: "index_creative_shares_caches_on_user_id_and_permission"
    t.index ["user_id"], name: "index_creative_shares_caches_on_user_id"
  end

  create_table "creatives", force: :cascade do |t|
    t.datetime "archived_at"
    t.integer "comments_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.json "data", default: {}, null: false
    t.text "description"
    t.integer "origin_id"
    t.integer "parent_id"
    t.float "progress", default: 0.0
    t.integer "revision", default: 0, null: false
    t.integer "sequence", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "public_id"
    t.index ["archived_at"], name: "index_creatives_on_archived_at", where: "archived_at IS NOT NULL"
    t.index ["origin_id"], name: "index_creatives_on_origin_id"
    t.index ["parent_id"], name: "index_creatives_on_parent_id"
    t.index ["public_id"], name: "index_creatives_on_public_id", unique: true
    t.index ["user_id", "parent_id", "sequence"], name: "index_creatives_on_user_parent_sequence"
  end

  create_table "devices", force: :cascade do |t|
    t.string "app_id"
    t.string "app_version"
    t.string "client_id", null: false
    t.datetime "created_at", null: false
    t.integer "device_type", null: false
    t.string "fcm_token", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["client_id"], name: "index_devices_on_client_id", unique: true
    t.index ["fcm_token"], name: "index_devices_on_fcm_token", unique: true
    t.index ["user_id"], name: "index_devices_on_user_id"
    t.check_constraint "device_type != 2", name: "devices_no_android_device_type"
  end

  create_table "emails", force: :cascade do |t|
    t.text "body"
    t.datetime "created_at", null: false
    t.string "email", null: false
    t.string "event", null: false
    t.string "subject", null: false
    t.datetime "updated_at", null: false
    t.integer "user_id"
    t.index ["user_id"], name: "index_emails_on_user_id"
  end

  create_table "github_accounts", force: :cascade do |t|
    t.boolean "agent_access_enabled", default: false, null: false
    t.string "avatar_url"
    t.datetime "created_at", null: false
    t.string "github_uid", null: false
    t.string "login", null: false
    t.string "name"
    t.text "retired_tokens"
    t.datetime "retired_tokens_due_at"
    t.string "token", null: false
    t.datetime "token_expires_at"
    t.datetime "token_leased_until"
    t.datetime "token_lent_at"
    t.datetime "token_revoked_at"
    t.datetime "token_rotated_at"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["github_uid"], name: "index_github_accounts_on_github_uid", unique: true
    t.index ["retired_tokens_due_at"], name: "index_github_accounts_on_retired_tokens_due_at"
    t.index ["token_leased_until"], name: "index_github_accounts_on_token_leased_until"
    t.index ["user_id"], name: "index_github_accounts_on_user_id", unique: true
  end

  create_table "github_repository_links", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "github_account_id", null: false
    t.datetime "last_synced_at"
    t.integer "markdown_root_creative_id"
    t.boolean "markdown_sync_enabled", default: false, null: false
    t.string "repository_full_name", null: false
    t.bigint "repository_id"
    t.string "sync_branch"
    t.datetime "updated_at", null: false
    t.bigint "webhook_hook_id"
    t.string "webhook_secret", null: false
    t.index ["creative_id", "repository_full_name"], name: "index_github_links_on_creative_and_repo", unique: true
    t.index ["creative_id"], name: "index_github_repository_links_on_creative_id"
    t.index ["github_account_id"], name: "index_github_repository_links_on_github_account_id"
    t.index ["markdown_root_creative_id"], name: "index_github_repository_links_on_markdown_root_creative_id", where: "markdown_root_creative_id IS NOT NULL"
    t.index ["markdown_sync_enabled"], name: "index_github_repository_links_on_markdown_sync_enabled"
    t.index ["repository_full_name"], name: "index_github_repository_links_on_repository_full_name"
    t.index ["repository_id"], name: "index_github_repository_links_on_repository_id"
    t.index ["webhook_hook_id"], name: "index_github_repository_links_on_webhook_hook_id"
  end

  create_table "github_webhook_deliveries", force: :cascade do |t|
    t.string "claim_token"
    t.datetime "created_at", null: false
    t.string "delivery_guid", null: false
    t.string "event"
    t.datetime "processed_at"
    t.index ["created_at"], name: "index_github_webhook_deliveries_on_created_at"
    t.index ["delivery_guid"], name: "index_github_webhook_deliveries_on_delivery_guid", unique: true
  end

  create_table "integration_settings", force: :cascade do |t|
    t.string "category", null: false
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.boolean "sensitive", default: true, null: false
    t.datetime "updated_at", null: false
    t.text "value"
    t.index ["category"], name: "index_integration_settings_on_category"
    t.index ["key"], name: "index_integration_settings_on_key", unique: true
  end

  create_table "invitations", force: :cascade do |t|
    t.datetime "accepted_at"
    t.datetime "clicked_at"
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.string "email"
    t.datetime "expires_at"
    t.integer "inviter_id", null: false
    t.integer "permission"
    t.datetime "updated_at", null: false
    t.index ["creative_id"], name: "index_invitations_on_creative_id"
    t.index ["inviter_id"], name: "index_invitations_on_inviter_id"
  end

  create_table "labels", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "owner_id"
    t.date "target_date"
    t.string "type"
    t.datetime "updated_at", null: false
    t.string "value"
    t.index ["creative_id", "type"], name: "index_labels_on_creative_id_and_type"
    t.index ["creative_id"], name: "index_labels_on_creative_id"
    t.index ["owner_id"], name: "index_labels_on_owner_id"
  end

  create_table "linear_accounts", force: :cascade do |t|
    t.text "access_token", null: false
    t.string "app_actor_id"
    t.datetime "created_at", null: false
    t.string "linear_uid", null: false
    t.text "refresh_token"
    t.datetime "token_expires_at"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "workspace_id"
    t.string "workspace_name"
    t.index ["linear_uid"], name: "index_linear_accounts_on_linear_uid", unique: true
    t.index ["user_id"], name: "index_linear_accounts_on_user_id", unique: true
  end

  create_table "linear_comment_links", force: :cascade do |t|
    t.integer "comment_id", null: false
    t.datetime "created_at", null: false
    t.integer "issue_link_id", null: false
    t.string "linear_comment_id", null: false
    t.datetime "remote_updated_at"
    t.datetime "updated_at", null: false
    t.index ["comment_id"], name: "index_linear_comment_links_on_comment_id", unique: true
    t.index ["issue_link_id"], name: "index_linear_comment_links_on_issue_link_id"
    t.index ["linear_comment_id"], name: "index_linear_comment_links_on_linear_comment_id", unique: true
  end

  create_table "linear_issue_links", force: :cascade do |t|
    t.string "content_hash"
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.datetime "last_outbound_at"
    t.string "linear_issue_id", null: false
    t.integer "local_version", default: 0, null: false
    t.string "parent_issue_id"
    t.integer "project_link_id", null: false
    t.datetime "remote_updated_at"
    t.integer "sync_state", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["creative_id"], name: "index_linear_issue_links_on_creative_id", unique: true
    t.index ["linear_issue_id"], name: "index_linear_issue_links_on_linear_issue_id", unique: true
    t.index ["project_link_id"], name: "index_linear_issue_links_on_project_link_id"
  end

  create_table "linear_project_links", force: :cascade do |t|
    t.integer "account_id", null: false
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.string "done_state_id"
    t.datetime "last_outbound_at"
    t.datetime "last_synced_at"
    t.string "linear_project_id", null: false
    t.integer "sync_state", default: 0, null: false
    t.string "team_id", null: false
    t.datetime "updated_at", null: false
    t.string "webhook_id"
    t.text "webhook_secret"
    t.index ["account_id"], name: "index_linear_project_links_on_account_id"
    t.index ["creative_id"], name: "index_linear_project_links_on_creative_id", unique: true
    t.index ["linear_project_id"], name: "index_linear_project_links_on_linear_project_id", unique: true
    t.index ["team_id"], name: "index_linear_project_links_on_team_id"
  end

  create_table "llm_models", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "created_by_id"
    t.string "llm_vendor", limit: 255, null: false
    t.string "name", limit: 255, null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_llm_models_on_created_by_id"
    t.index ["llm_vendor", "name"], name: "index_llm_models_on_llm_vendor_and_name", unique: true
  end

  create_table "llm_usage_requesters", force: :cascade do |t|
    t.bigint "llm_usage_id", null: false
    t.bigint "user_id", null: false
    t.index ["llm_usage_id"], name: "index_llm_usage_requesters_on_llm_usage_id"
    t.index ["user_id", "llm_usage_id"], name: "index_llm_usage_requesters_on_user_id_and_llm_usage_id", unique: true
  end

  create_table "llm_usages", force: :cascade do |t|
    t.bigint "activity_log_id"
    t.bigint "agent_id"
    t.bigint "cache_read_tokens"
    t.bigint "cache_write_tokens"
    t.datetime "created_at", null: false
    t.bigint "creative_id"
    t.string "event_key", null: false
    t.string "execution_id", null: false
    t.bigint "input_tokens"
    t.string "measurement", default: "call", null: false
    t.string "model", null: false
    t.integer "normalization_version", default: 1, null: false
    t.datetime "occurred_at", null: false
    t.bigint "output_tokens"
    t.bigint "owner_id"
    t.json "raw_usage", default: {}, null: false
    t.bigint "requester_id"
    t.json "requester_ids", default: [], null: false
    t.string "requester_kind", null: false
    t.json "source_comment_ids", default: [], null: false
    t.bigint "task_id"
    t.bigint "topic_id"
    t.datetime "updated_at", null: false
    t.string "vendor", null: false
    t.bigint "agent_gateway_id"
    t.string "runtime_engine"
    t.string "runtime_engine_version"
    t.bigint "context_tokens"
    t.bigint "context_window"
    t.index ["agent_gateway_id"], name: "index_llm_usages_on_agent_gateway_id"
    t.index ["agent_id", "occurred_at"], name: "index_llm_usages_on_agent_id_and_occurred_at"
    t.index ["event_key"], name: "index_llm_usages_on_event_key", unique: true
    t.index ["execution_id"], name: "index_llm_usages_on_execution_id"
    t.index ["occurred_at"], name: "index_llm_usages_on_occurred_at"
    t.index ["owner_id", "occurred_at"], name: "index_llm_usages_on_owner_id_and_occurred_at"
    t.index ["requester_id", "occurred_at"], name: "index_llm_usages_on_requester_id_and_occurred_at"
    t.index ["task_id"], name: "index_llm_usages_on_task_id"
    t.index ["topic_id", "occurred_at"], name: "index_llm_usages_on_topic_id_and_occurred_at"
  end

  create_table "mcp_tools", force: :cascade do |t|
    t.datetime "approved_at"
    t.string "checksum"
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.json "definition", default: {}
    t.text "description"
    t.string "name", null: false
    t.boolean "requires_approval", default: false, null: false
    t.text "source_code"
    t.datetime "updated_at", null: false
    t.index ["creative_id"], name: "index_mcp_tools_on_creative_id"
    t.index ["name"], name: "index_mcp_tools_on_name", unique: true
  end

  create_table "notion_accounts", force: :cascade do |t|
    t.string "bot_id"
    t.datetime "created_at", null: false
    t.string "notion_uid", null: false
    t.string "token", null: false
    t.datetime "token_expires_at"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "workspace_id"
    t.string "workspace_name"
    t.index ["notion_uid"], name: "index_notion_accounts_on_notion_uid", unique: true
    t.index ["user_id"], name: "index_notion_accounts_on_user_id", unique: true
  end

  create_table "notion_block_links", force: :cascade do |t|
    t.string "block_id", null: false
    t.string "content_hash"
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "notion_page_link_id", null: false
    t.datetime "updated_at", null: false
    t.index ["creative_id"], name: "index_notion_block_links_on_creative_id"
    t.index ["notion_page_link_id", "block_id"], name: "index_notion_block_links_on_page_link_and_block", unique: true
    t.index ["notion_page_link_id"], name: "index_notion_block_links_on_notion_page_link_id"
  end

  create_table "notion_page_links", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.datetime "last_synced_at"
    t.integer "notion_account_id", null: false
    t.string "page_id", null: false
    t.string "page_title"
    t.string "page_url"
    t.string "parent_page_id"
    t.datetime "updated_at", null: false
    t.index ["creative_id", "page_id"], name: "index_notion_links_on_creative_and_page", unique: true
    t.index ["creative_id"], name: "index_notion_page_links_on_creative_id"
    t.index ["notion_account_id"], name: "index_notion_page_links_on_notion_account_id"
    t.index ["page_id"], name: "index_notion_page_links_on_page_id", unique: true
  end

  create_table "notion_page_nodes", force: :cascade do |t|
    t.integer "notion_page_link_id", null: false
    t.bigint "creative_id", null: false
    t.string "page_id", null: false
    t.string "parent_page_id", null: false
    t.string "content_hash"
    t.json "body_block_ids", default: [], null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["notion_page_link_id", "creative_id"], name: "index_notion_nodes_on_export_and_creative", unique: true
    t.index ["notion_page_link_id"], name: "index_notion_page_nodes_on_notion_page_link_id"
    t.index ["page_id"], name: "index_notion_page_nodes_on_page_id", unique: true
  end

  create_table "oauth_access_grants", force: :cascade do |t|
    t.integer "application_id", null: false
    t.datetime "created_at", null: false
    t.integer "expires_in", null: false
    t.text "redirect_uri", null: false
    t.integer "resource_owner_id", null: false
    t.datetime "revoked_at"
    t.string "scopes", default: "", null: false
    t.string "token", null: false
    t.index ["application_id"], name: "index_oauth_access_grants_on_application_id"
    t.index ["resource_owner_id"], name: "index_oauth_access_grants_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_grants_on_token", unique: true
  end

  create_table "oauth_access_tokens", force: :cascade do |t|
    t.integer "application_id", null: false
    t.datetime "created_at", null: false
    t.integer "expires_in"
    t.string "previous_refresh_token", default: "", null: false
    t.string "refresh_token"
    t.integer "resource_owner_id"
    t.datetime "revoked_at"
    t.string "scopes"
    t.string "token", null: false
    t.index ["application_id"], name: "index_oauth_access_tokens_on_application_id"
    t.index ["refresh_token"], name: "index_oauth_access_tokens_on_refresh_token", unique: true
    t.index ["resource_owner_id"], name: "index_oauth_access_tokens_on_resource_owner_id"
    t.index ["token"], name: "index_oauth_access_tokens_on_token", unique: true
  end

  create_table "oauth_applications", force: :cascade do |t|
    t.boolean "confidential", default: true, null: false
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.bigint "owner_id"
    t.string "owner_type"
    t.text "redirect_uri", null: false
    t.string "scopes", default: "", null: false
    t.string "secret", null: false
    t.string "uid", null: false
    t.datetime "updated_at", null: false
    t.index ["owner_id", "owner_type"], name: "index_oauth_applications_on_owner_id_and_owner_type"
    t.index ["uid"], name: "index_oauth_applications_on_uid", unique: true
  end

  create_table "openclaw_pending_callbacks", force: :cascade do |t|
    t.integer "comment_id"
    t.text "context"
    t.datetime "created_at", null: false
    t.integer "creative_id"
    t.datetime "expires_at", null: false
    t.string "nonce", null: false
    t.integer "thread_id"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["expires_at"], name: "index_openclaw_pending_callbacks_on_expires_at"
    t.index ["nonce"], name: "index_openclaw_pending_callbacks_on_nonce", unique: true
    t.index ["user_id"], name: "index_openclaw_pending_callbacks_on_user_id"
  end

  create_table "openclaw_processed_ai_runs", force: :cascade do |t|
    t.integer "comment_id"
    t.datetime "created_at", null: false
    t.string "run_id", null: false
    t.datetime "updated_at", null: false
    t.index ["comment_id"], name: "index_openclaw_processed_ai_runs_on_comment_id"
    t.index ["run_id"], name: "index_openclaw_processed_ai_runs_on_run_id", unique: true
  end

  create_table "orchestrator_policies", force: :cascade do |t|
    t.json "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.string "policy_type", null: false
    t.integer "priority", default: 100, null: false
    t.bigint "scope_id"
    t.string "scope_type"
    t.datetime "updated_at", null: false
    t.index ["policy_type", "enabled"], name: "index_orchestrator_policies_on_policy_type_and_enabled"
    t.index ["priority"], name: "index_orchestrator_policies_on_priority"
    t.index ["scope_type", "scope_id"], name: "index_orchestrator_policies_on_scope_type_and_scope_id"
  end

  create_table "retired_task_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "execution_job_id", null: false
    t.datetime "updated_at", null: false
    t.index ["execution_job_id"], name: "index_retired_task_executions_on_execution_job_id", unique: true
  end

  create_table "sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "ip_address"
    t.datetime "last_active_at"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.integer "user_id", null: false
    t.index ["last_active_at"], name: "index_sessions_on_last_active_at"
    t.index ["user_id"], name: "index_sessions_on_user_id"
  end

  create_table "slack_accounts", force: :cascade do |t|
    t.string "access_token", null: false
    t.string "authed_user_id"
    t.datetime "created_at", null: false
    t.string "scopes"
    t.string "team_id", null: false
    t.string "team_name", null: false
    t.datetime "token_expires_at"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["team_id"], name: "index_slack_accounts_on_team_id", unique: true
    t.index ["user_id"], name: "index_slack_accounts_on_user_id"
  end

  create_table "slack_channel_links", force: :cascade do |t|
    t.string "channel_id", null: false
    t.string "channel_name", null: false
    t.datetime "created_at", null: false
    t.integer "created_by_id", null: false
    t.integer "creative_id", null: false
    t.datetime "last_synced_at"
    t.integer "slack_account_id", null: false
    t.datetime "updated_at", null: false
    t.index ["channel_id"], name: "index_slack_channel_links_on_channel_id"
    t.index ["created_by_id"], name: "index_slack_channel_links_on_created_by_id"
    t.index ["creative_id", "channel_id"], name: "index_slack_channel_links_on_creative_id_and_channel_id", unique: true
    t.index ["creative_id"], name: "index_slack_channel_links_on_creative_id"
    t.index ["slack_account_id"], name: "index_slack_channel_links_on_slack_account_id"
  end

  create_table "slack_comment_links", force: :cascade do |t|
    t.integer "comment_id", null: false
    t.datetime "created_at", null: false
    t.string "message_ts", null: false
    t.integer "slack_channel_link_id", null: false
    t.datetime "updated_at", null: false
    t.index ["comment_id"], name: "index_slack_comment_links_on_comment_id"
    t.index ["slack_channel_link_id", "message_ts"], name: "idx_slack_comment_links_on_channel_and_ts", unique: true
    t.index ["slack_channel_link_id"], name: "index_slack_comment_links_on_slack_channel_link_id"
  end

  create_table "slack_inbound_reservations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "message_ts", null: false
    t.integer "slack_channel_link_id", null: false
    t.datetime "updated_at", null: false
    t.index ["slack_channel_link_id", "message_ts"], name: "idx_slack_inbound_reservations_on_channel_and_ts", unique: true
    t.index ["slack_channel_link_id"], name: "index_slack_inbound_reservations_on_slack_channel_link_id"
  end

  create_table "slack_message_logs", force: :cascade do |t|
    t.integer "comment_id"
    t.datetime "created_at", null: false
    t.text "error_message"
    t.text "message", null: false
    t.string "message_ts"
    t.integer "sender_id"
    t.integer "slack_channel_link_id", null: false
    t.string "status", default: "queued", null: false
    t.datetime "updated_at", null: false
    t.index ["comment_id"], name: "index_slack_message_logs_on_comment_id"
    t.index ["sender_id"], name: "index_slack_message_logs_on_sender_id"
    t.index ["slack_channel_link_id"], name: "index_slack_message_logs_on_slack_channel_link_id"
  end

  create_table "slack_user_mappings", force: :cascade do |t|
    t.integer "collavre_user_id", null: false
    t.datetime "created_at", null: false
    t.string "display_name"
    t.string "email"
    t.integer "slack_account_id", null: false
    t.string "slack_user_id", null: false
    t.datetime "updated_at", null: false
    t.index ["collavre_user_id"], name: "index_slack_user_mappings_on_collavre_user_id"
    t.index ["slack_account_id", "slack_user_id"], name: "idx_on_slack_account_id_slack_user_id_61fd29dc59", unique: true
    t.index ["slack_account_id"], name: "index_slack_user_mappings_on_slack_account_id"
  end

  create_table "solid_cable_messages", force: :cascade do |t|
    t.binary "channel", limit: 1024, null: false
    t.integer "channel_hash", limit: 8, null: false
    t.datetime "created_at", null: false
    t.binary "payload", limit: 536870912, null: false
    t.index ["channel"], name: "index_solid_cable_messages_on_channel"
    t.index ["channel_hash"], name: "index_solid_cable_messages_on_channel_hash"
    t.index ["created_at"], name: "index_solid_cable_messages_on_created_at"
  end

  create_table "solid_cache_entries", force: :cascade do |t|
    t.integer "byte_size", limit: 4, null: false
    t.datetime "created_at", null: false
    t.binary "key", limit: 1024, null: false
    t.integer "key_hash", limit: 8, null: false
    t.binary "value", limit: 536870912, null: false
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

  create_table "system_settings", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.text "value"
    t.index ["key"], name: "index_system_settings_on_key", unique: true
  end

  create_table "tags", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.integer "label_id"
    t.datetime "updated_at", null: false
    t.string "value"
    t.index ["creative_id"], name: "index_tags_on_creative_id"
    t.index ["label_id"], name: "index_tags_on_label_id"
  end

  create_table "task_actions", force: :cascade do |t|
    t.string "action_type"
    t.datetime "created_at", null: false
    t.json "payload"
    t.json "result"
    t.string "status", default: "pending"
    t.integer "task_id", null: false
    t.datetime "updated_at", null: false
    t.index ["task_id"], name: "index_task_actions_on_task_id"
  end

  create_table "task_merged_instructions", force: :cascade do |t|
    t.bigint "task_id", null: false
    t.bigint "comment_id", null: false
    t.index ["comment_id", "task_id"], name: "index_task_merged_instructions_on_comment_id_and_task_id", unique: true
    t.index ["task_id"], name: "index_task_merged_instructions_on_task_id"
  end

  create_table "tasks", force: :cascade do |t|
    t.integer "agent_id", null: false
    t.datetime "created_at", null: false
    t.integer "creative_id"
    t.string "name"
    t.json "pending_tool_call"
    t.integer "resume_count", default: 0, null: false
    t.datetime "resume_not_before"
    t.string "status", default: "pending"
    t.string "suspend_reason"
    t.datetime "suspended_at"
    t.string "suspended_from"
    t.integer "topic_id"
    t.string "trigger_event_name"
    t.json "trigger_event_payload"
    t.datetime "updated_at", null: false
    t.json "usage_attribution", default: {}, null: false
    t.string "waiting_notice_scope"
    t.integer "workflow_execution_id"
    t.string "workflow_stop_reason"
    t.bigint "trigger_comment_id"
    t.string "event_causation_id"
    t.bigint "last_agent_gateway_id"
    t.index ["agent_id"], name: "index_tasks_on_agent_id"
    t.index ["creative_id"], name: "index_tasks_on_creative_id"
    t.index ["event_causation_id"], name: "index_tasks_on_event_causation_id"
    t.index ["last_agent_gateway_id"], name: "index_tasks_on_last_agent_gateway_id"
    t.index ["status", "resume_not_before"], name: "index_tasks_on_status_and_resume_not_before"
    t.index ["topic_id", "status"], name: "index_tasks_on_topic_id_and_status"
    t.index ["trigger_comment_id"], name: "index_tasks_on_trigger_comment_id"
    t.index ["workflow_execution_id", "agent_id"], name: "workflow_task_identity", unique: true
    t.index ["workflow_execution_id"], name: "index_tasks_on_workflow_execution_id"
  end

  create_table "tool_usage_requesters", force: :cascade do |t|
    t.bigint "tool_usage_id", null: false
    t.bigint "user_id", null: false
    t.index ["tool_usage_id"], name: "index_tool_usage_requesters_on_tool_usage_id"
    t.index ["user_id", "tool_usage_id"], name: "index_tool_usage_requesters_on_user_id_and_tool_usage_id", unique: true
  end

  create_table "tool_usages", force: :cascade do |t|
    t.bigint "agent_id"
    t.bigint "agent_workspace_id"
    t.string "arguments_digest"
    t.datetime "created_at", null: false
    t.bigint "creative_id"
    t.integer "duration_ms"
    t.string "event_key", null: false
    t.string "execution_id", null: false
    t.datetime "occurred_at", null: false
    t.bigint "owner_id"
    t.bigint "requester_id"
    t.json "requester_ids", default: [], null: false
    t.string "requester_kind", null: false
    t.string "source", null: false
    t.json "source_comment_ids", default: [], null: false
    t.boolean "succeeded", default: true, null: false
    t.bigint "task_id"
    t.string "tool_name", null: false
    t.bigint "topic_id"
    t.datetime "updated_at", null: false
    t.index ["agent_id", "occurred_at"], name: "index_tool_usages_on_agent_id_and_occurred_at"
    t.index ["agent_workspace_id", "tool_name", "occurred_at"], name: "index_tool_usages_on_workspace_tool_and_time"
    t.index ["event_key"], name: "index_tool_usages_on_event_key", unique: true
    t.index ["execution_id"], name: "index_tool_usages_on_execution_id"
    t.index ["owner_id", "occurred_at"], name: "index_tool_usages_on_owner_id_and_occurred_at"
    t.index ["requester_id", "occurred_at"], name: "index_tool_usages_on_requester_id_and_occurred_at"
    t.index ["task_id"], name: "index_tool_usages_on_task_id"
    t.index ["tool_name", "occurred_at"], name: "index_tool_usages_on_tool_name_and_occurred_at"
  end

  create_table "topics", force: :cascade do |t|
    t.datetime "archived_at"
    t.datetime "created_at", null: false
    t.integer "creative_id", null: false
    t.string "name", null: false
    t.integer "position", default: 0, null: false
    t.integer "primary_agent_id"
    t.string "session_id"
    t.integer "source_topic_id"
    t.string "system_kind"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["archived_at"], name: "index_topics_on_archived_at", where: "archived_at IS NOT NULL"
    t.index ["creative_id", "name"], name: "index_topics_on_creative_id_and_name", unique: true
    t.index ["creative_id", "position"], name: "index_topics_on_creative_id_and_position"
    t.index ["creative_id", "system_kind"], name: "index_topics_on_creative_id_and_system_kind", unique: true
    t.index ["creative_id"], name: "index_topics_on_creative_id"
    t.index ["primary_agent_id", "session_id"], name: "index_topics_on_primary_agent_and_session"
    t.index ["primary_agent_id"], name: "index_topics_on_primary_agent_id"
    t.index ["source_topic_id"], name: "index_topics_on_source_topic_id"
    t.index ["user_id"], name: "index_topics_on_user_id"
  end

  create_table "user_creative_preferences", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "creative_id"
    t.json "expanded_status", default: {}, null: false
    t.boolean "last_topic_all_messages", default: false, null: false
    t.integer "last_topic_id"
    t.integer "last_topic_revision", default: 0, null: false
    t.bigint "last_topic_save_fence_applied", default: 0, null: false
    t.bigint "last_topic_save_fence_issued", default: 0, null: false
    t.integer "last_topic_save_sequence"
    t.json "last_topic_save_sequences", default: {}, null: false
    t.string "last_topic_save_session_id"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.index ["creative_id", "user_id"], name: "index_user_creative_preferences_on_creative_id_and_user_id", unique: true
    t.index ["creative_id"], name: "index_user_creative_preferences_on_creative_id"
    t.index ["last_topic_id"], name: "index_user_creative_preferences_on_last_topic_id"
    t.index ["user_id"], name: "index_user_creative_preferences_on_user_id"
    t.index ["user_id"], name: "index_user_creative_preferences_on_user_id_root_unique", unique: true, where: "creative_id IS NULL"
  end

  create_table "user_notices", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.string "notice_key", null: false
    t.datetime "snoozed_until"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id", "notice_key"], name: "index_user_notices_on_user_id_and_notice_key", unique: true
  end

  create_table "user_themes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name"
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.json "variables"
    t.index ["user_id"], name: "index_user_themes_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.text "agent_conf"
    t.integer "agent_gateway_id"
    t.string "avatar_url"
    t.string "calendar_id"
    t.boolean "codex_fast_mode", default: false, null: false
    t.datetime "created_at", null: false
    t.integer "created_by_id"
    t.boolean "creative_workspace_enabled", default: true, null: false
    t.string "desktop_preset_adapter"
    t.json "dismissed_notices"
    t.string "email", null: false
    t.datetime "email_verified_at"
    t.datetime "endpoint_health_checked_at"
    t.string "endpoint_health_error"
    t.integer "endpoint_health_status", default: 0, null: false
    t.json "expansion_save_sequences", default: {}, null: false
    t.integer "failed_login_attempts", default: 0, null: false
    t.string "gateway_url"
    t.string "google_access_token"
    t.string "google_refresh_token"
    t.datetime "google_token_expires_at"
    t.string "google_uid"
    t.boolean "justify_creative_descriptions", default: true, null: false
    t.datetime "last_visited_creative_at"
    t.string "last_visited_creative_client_id"
    t.integer "last_visited_creative_id"
    t.bigint "last_visited_creative_issued_sequence"
    t.bigint "last_visited_creative_visit_sequence"
    t.string "llm_api_key"
    t.string "llm_model"
    t.string "llm_vendor"
    t.string "locale"
    t.datetime "locked_at"
    t.string "name", null: false
    t.boolean "notifications_enabled"
    t.string "password_digest", null: false
    t.datetime "quota_blocked_until"
    t.string "quota_probe_generation"
    t.bigint "quota_probe_task_id"
    t.integer "quota_retry_count", default: 0, null: false
    t.boolean "quota_retry_exhausted", default: false, null: false
    t.string "reasoning_effort"
    t.text "routing_expression"
    t.string "routing_subscription_token"
    t.boolean "searchable", default: false, null: false
    t.boolean "system_admin", default: false, null: false
    t.text "system_prompt"
    t.string "theme"
    t.string "timezone"
    t.json "tools"
    t.boolean "typo_correction_enabled", default: true, null: false
    t.boolean "typo_correction_in_chat", default: true, null: false
    t.boolean "typo_correction_in_editor", default: false, null: false
    t.boolean "typo_correction_on_physical_keyboard", default: false, null: false
    t.boolean "typo_correction_on_soft_keyboard", default: true, null: false
    t.boolean "typo_correction_on_voice", default: true, null: false
    t.integer "typo_correction_threshold", default: 80, null: false
    t.datetime "updated_at", null: false
    t.string "webauthn_id"
    t.boolean "system_agent", default: false, null: false
    t.boolean "auto_translation_enabled", default: false, null: false
    t.index ["agent_gateway_id"], name: "index_users_on_agent_gateway_id"
    t.index ["created_at", "id"], name: "index_users_on_created_at_and_id"
    t.index ["desktop_preset_adapter"], name: "index_users_on_desktop_preset_adapter", unique: true, where: "desktop_preset_adapter IS NOT NULL"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["last_visited_creative_id"], name: "index_users_on_last_visited_creative_id"
    t.index ["searchable"], name: "index_users_on_searchable"
    t.index ["system_admin"], name: "index_users_on_system_admin"
  end

  create_table "webauthn_credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "nickname"
    t.string "public_key", null: false
    t.integer "sign_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.integer "user_id", null: false
    t.string "webauthn_id", null: false
    t.index ["user_id"], name: "index_webauthn_credentials_on_user_id"
    t.index ["webauthn_id"], name: "index_webauthn_credentials_on_webauthn_id", unique: true
  end

  create_table "workflow_chains", force: :cascade do |t|
    t.string "correlation_id", null: false
    t.datetime "created_at", null: false
    t.bigint "creative_id", null: false
    t.integer "root_depth", null: false
    t.integer "step_count", default: 0, null: false
    t.integer "task_count", default: 0, null: false
    t.bigint "topic_id", default: 0, null: false
    t.datetime "updated_at", null: false
    t.index ["correlation_id", "creative_id", "topic_id"], name: "workflow_chain_identity", unique: true
  end

  create_table "workflow_executions", force: :cascade do |t|
    t.integer "chain_id", null: false
    t.json "context", null: false
    t.datetime "created_at", null: false
    t.json "decisions", default: [], null: false
    t.string "input_event_id", null: false
    t.bigint "owner_id"
    t.string "reason"
    t.boolean "reserved", default: false, null: false
    t.bigint "rule_id", null: false
    t.json "rule_snapshot", null: false
    t.datetime "sealed_at"
    t.json "selected_agent_ids", default: [], null: false
    t.datetime "updated_at", null: false
    t.index ["chain_id", "input_event_id"], name: "workflow_execution_identity", unique: true
    t.index ["chain_id", "rule_id"], name: "index_workflow_executions_on_chain_id_and_rule_id"
    t.index ["chain_id"], name: "index_workflow_executions_on_chain_id"
    t.index ["sealed_at"], name: "index_workflow_executions_on_sealed_at"
  end

  create_table "workflow_hook_runs", force: :cascade do |t|
    t.bigint "rule_id", null: false
    t.integer "comment_id", null: false
    t.string "status", default: "running", null: false
    t.json "result"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["comment_id"], name: "index_workflow_hook_runs_on_comment_id"
    t.index ["rule_id", "comment_id"], name: "workflow_hook_run_identity", unique: true
  end

  create_table "workflow_outboxes", force: :cascade do |t|
    t.bigint "agent_id"
    t.integer "attempts", default: 0, null: false
    t.string "claim_token"
    t.datetime "claimed_at"
    t.json "context", null: false
    t.datetime "created_at", null: false
    t.datetime "due_at", null: false
    t.integer "execution_id", null: false
    t.string "key", null: false
    t.json "ordinary_delivery"
    t.string "reason"
    t.bigint "reply_comment_id"
    t.string "state", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["execution_id", "key"], name: "index_workflow_outboxes_on_execution_id_and_key", unique: true
    t.index ["execution_id"], name: "index_workflow_outboxes_on_execution_id"
    t.index ["state", "due_at", "claimed_at"], name: "index_workflow_outboxes_on_state_and_due_at_and_claimed_at"
  end

  create_table "workflow_receipts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "event_name", null: false
    t.integer "execution_id", null: false
    t.string "job_id", null: false
    t.string "source", null: false
    t.datetime "updated_at", null: false
    t.index ["execution_id"], name: "index_workflow_receipts_on_execution_id"
    t.index ["source", "event_name", "job_id"], name: "workflow_receipt_identity", unique: true
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "activity_logs", "comments"
  add_foreign_key "activity_logs", "creatives"
  add_foreign_key "activity_logs", "users"
  add_foreign_key "agent_gateway_tunnel_chunks", "agent_gateway_tunnel_jobs", column: "tunnel_job_id", on_delete: :cascade
  add_foreign_key "agent_gateway_tunnel_jobs", "agent_gateways", on_delete: :cascade
  add_foreign_key "agent_gateways", "users", column: "owner_id"
  add_foreign_key "agent_workspaces", "agent_gateways"
  add_foreign_key "agent_workspaces", "users"
  add_foreign_key "agent_workspaces", "users", column: "agent_id"
  add_foreign_key "calendar_events", "creatives"
  add_foreign_key "calendar_events", "users"
  add_foreign_key "channels", "topics"
  add_foreign_key "collavre_loop_runs", "creatives", on_delete: :cascade
  add_foreign_key "collavre_loop_runs", "topics", on_delete: :cascade
  add_foreign_key "comment_notification_deliveries", "workflow_executions"
  add_foreign_key "comment_reactions", "comments"
  add_foreign_key "comment_reactions", "users"
  add_foreign_key "comment_read_pointers", "creatives"
  add_foreign_key "comment_read_pointers", "topics", on_delete: :cascade
  add_foreign_key "comment_read_pointers", "users"
  add_foreign_key "comment_snapshots", "comments", column: "result_comment_id", on_delete: :nullify
  add_foreign_key "comment_snapshots", "creatives"
  add_foreign_key "comment_snapshots", "topics"
  add_foreign_key "comment_snapshots", "users"
  add_foreign_key "comment_versions", "comments"
  add_foreign_key "comment_versions", "comments", column: "review_comment_id"
  add_foreign_key "comments", "comment_versions", column: "selected_version_id"
  add_foreign_key "comments", "creatives"
  add_foreign_key "comments", "topics"
  add_foreign_key "comments", "users"
  add_foreign_key "comments", "users", column: "action_executed_by_id"
  add_foreign_key "comments", "users", column: "approver_id"
  add_foreign_key "contacts", "users"
  add_foreign_key "contacts", "users", column: "contact_user_id"
  add_foreign_key "creative_changes", "creative_change_sets", on_delete: :cascade
  add_foreign_key "creative_shares", "creatives"
  add_foreign_key "creative_shares", "users"
  add_foreign_key "creative_shares", "users", column: "shared_by_id", on_delete: :nullify
  add_foreign_key "creatives", "creatives", column: "origin_id"
  add_foreign_key "creatives", "creatives", column: "parent_id"
  add_foreign_key "creatives", "users"
  add_foreign_key "devices", "users"
  add_foreign_key "emails", "users"
  add_foreign_key "github_accounts", "users"
  add_foreign_key "github_repository_links", "creatives"
  add_foreign_key "github_repository_links", "github_accounts"
  add_foreign_key "invitations", "creatives"
  add_foreign_key "invitations", "users", column: "inviter_id"
  add_foreign_key "labels", "creatives"
  add_foreign_key "labels", "users", column: "owner_id"
  add_foreign_key "linear_comment_links", "linear_issue_links", column: "issue_link_id"
  add_foreign_key "linear_issue_links", "linear_project_links", column: "project_link_id"
  add_foreign_key "linear_project_links", "linear_accounts", column: "account_id"
  add_foreign_key "llm_models", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "llm_usage_requesters", "llm_usages", on_delete: :cascade
  add_foreign_key "mcp_tools", "creatives"
  add_foreign_key "notion_block_links", "notion_page_links"
  add_foreign_key "notion_page_links", "notion_accounts"
  add_foreign_key "notion_page_nodes", "notion_page_links"
  add_foreign_key "oauth_access_grants", "oauth_applications", column: "application_id"
  add_foreign_key "oauth_access_tokens", "oauth_applications", column: "application_id"
  add_foreign_key "openclaw_pending_callbacks", "users"
  add_foreign_key "openclaw_processed_ai_runs", "comments", on_delete: :nullify
  add_foreign_key "sessions", "users"
  add_foreign_key "slack_accounts", "users"
  add_foreign_key "slack_channel_links", "creatives"
  add_foreign_key "slack_channel_links", "slack_accounts"
  add_foreign_key "slack_channel_links", "users", column: "created_by_id"
  add_foreign_key "slack_comment_links", "comments", on_delete: :cascade
  add_foreign_key "slack_comment_links", "slack_channel_links"
  add_foreign_key "slack_inbound_reservations", "slack_channel_links", on_delete: :cascade
  add_foreign_key "slack_message_logs", "comments", on_delete: :cascade
  add_foreign_key "slack_message_logs", "slack_channel_links"
  add_foreign_key "slack_message_logs", "users", column: "sender_id"
  add_foreign_key "slack_user_mappings", "slack_accounts"
  add_foreign_key "slack_user_mappings", "users", column: "collavre_user_id"
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "tags", "creatives"
  add_foreign_key "tags", "labels"
  add_foreign_key "task_actions", "tasks"
  add_foreign_key "tasks", "creatives", on_delete: :nullify
  add_foreign_key "tasks", "users", column: "agent_id"
  add_foreign_key "tasks", "workflow_executions"
  add_foreign_key "tool_usage_requesters", "tool_usages", on_delete: :cascade
  add_foreign_key "topics", "creatives"
  add_foreign_key "topics", "topics", column: "source_topic_id", on_delete: :nullify
  add_foreign_key "topics", "users"
  add_foreign_key "user_creative_preferences", "creatives"
  add_foreign_key "user_creative_preferences", "topics", column: "last_topic_id", on_delete: :nullify
  add_foreign_key "user_creative_preferences", "users"
  add_foreign_key "user_notices", "users", on_delete: :cascade
  add_foreign_key "user_themes", "users"
  add_foreign_key "users", "agent_gateways"
  add_foreign_key "users", "creatives", column: "last_visited_creative_id", on_delete: :nullify
  add_foreign_key "webauthn_credentials", "users"
  add_foreign_key "workflow_executions", "workflow_chains", column: "chain_id"
  add_foreign_key "workflow_hook_runs", "comments", on_delete: :cascade
  add_foreign_key "workflow_outboxes", "workflow_executions", column: "execution_id"
  add_foreign_key "workflow_receipts", "workflow_executions", column: "execution_id"
end
